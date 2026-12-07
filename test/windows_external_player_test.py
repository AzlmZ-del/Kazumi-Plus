"""Compile production Windows external playback with isolated Win32 fault injection."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
HARNESS = r'''
#include <windows.h>
#include <shellapi.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <flutter/method_result.h>
#include <iostream>
#include <memory>
#include <string>
#include "external_player_utils.h"
int failure = 0, creates = 0, writes = 0, closes = 0, deletes = 0, launches = 0;
std::string captured_playlist;
std::wstring launched_path;
DWORD Temp(DWORD size, LPWSTR output) {
  if (failure == 1) { SetLastError(ERROR_PATH_NOT_FOUND); return 0; }
  if (failure == 2) return MAX_PATH + 10;
  wcscpy_s(output, size, L"C:\\test-\u52a8\u753b\\");
  return static_cast<DWORD>(wcslen(output));
}
HANDLE Create(LPCWSTR, DWORD, DWORD, LPSECURITY_ATTRIBUTES, DWORD disposition, DWORD, HANDLE) {
  ++creates;
  if (disposition != CREATE_NEW) std::exit(2);
  if (failure == 3) { SetLastError(ERROR_ACCESS_DENIED); return INVALID_HANDLE_VALUE; }
  return reinterpret_cast<HANDLE>(static_cast<INT_PTR>(123));
}
BOOL Write(HANDLE, LPCVOID data, DWORD size, LPDWORD written, LPOVERLAPPED) {
  ++writes;
  captured_playlist.assign(static_cast<const char*>(data), size);
  *written = failure == 5 ? size - 1 : size;
  SetLastError(ERROR_DISK_FULL);
  return failure == 4 ? FALSE : TRUE;
}
BOOL Close(HANDLE) { ++closes; SetLastError(ERROR_WRITE_FAULT); return failure == 6 ? FALSE : TRUE; }
BOOL Delete(LPCWSTR) { ++deletes; return TRUE; }
BOOL Shell(SHELLEXECUTEINFOW* info) {
  ++launches;
  launched_path = info->lpFile;
  if (std::wstring(info->lpVerb) != L"openas") std::exit(2);
  SetLastError(ERROR_NO_ASSOCIATION);
  return failure == 7 ? FALSE : TRUE;
}
#define GetTempPathW Temp
#define CreateFileW Create
#define WriteFile Write
#define CloseHandle Close
#define DeleteFileW Delete
#define ShellExecuteExW Shell
#include "external_player_utils.cpp"
#undef GetTempPathW
#undef CreateFileW
#undef WriteFile
#undef CloseHandle
#undef DeleteFileW
#undef ShellExecuteExW
using flutter::EncodableValue;
using flutter::EncodableMap;
struct Result : flutter::MethodResult<> {
  int replies = 0;
  bool success = false;
  std::string error;
  int64_t system_error = 0;
  Result() = default;
  Result(Result&& other) : replies(other.replies), success(other.success), error(std::move(other.error)), system_error(other.system_error) {}
  void SuccessInternal(const EncodableValue*) override { ++replies; success = true; }
  void ErrorInternal(const std::string& code, const std::string&,
                     const EncodableValue* details) override {
    ++replies; error = code;
    if (details) system_error = std::get<int64_t>(*details);
  }
  void NotImplementedInternal() override { ++replies; error = "NotImplemented"; }
};
void Invoke(const EncodableValue* input, Result* result) {
  flutter::MethodCall<> call("openWithMime", input ? std::make_unique<EncodableValue>(*input) : nullptr);
// HANDLER
}
void Require(bool condition, const char* label) {
  if (!condition) { std::cerr << "FAIL " << label << '\n'; std::exit(1); }
}
Result Query(const EncodableValue* input) {
  creates = writes = closes = deletes = launches = 0;
  captured_playlist.clear(); launched_path.clear();
  Result result;
  Invoke(input, &result);
  Require(result.replies == 1, "one channel reply");
  return result;
}
int main() {
  const std::string url = u8"https://example.com/\u52a8\u753b/\U0001f600.mp4?x=1&y=2";
  const EncodableValue input(EncodableMap{{EncodableValue("url"), EncodableValue(url)}});
  const char* errors[] = {"", "TempDirectoryFailed", "TempDirectoryFailed", "PlaylistCreateFailed",
                          "PlaylistWriteFailed", "PlaylistWriteFailed", "PlaylistWriteFailed", "PlayerLaunchFailed"};
  const DWORD system_errors[] = {ERROR_SUCCESS, ERROR_PATH_NOT_FOUND, ERROR_INSUFFICIENT_BUFFER,
      ERROR_ACCESS_DENIED, ERROR_DISK_FULL, ERROR_WRITE_FAULT, ERROR_WRITE_FAULT, ERROR_NO_ASSOCIATION};
  for (failure = 0; failure <= 7; ++failure) {
    const auto result = Query(&input);
    if (!failure) {
      Require(result.success && result.error.empty(), "success");
      Require(captured_playlist == "#EXTM3U\n" + url + "\n", "UTF-8 captured_playlist bytes");
      Require(launched_path.find(L"C:\\test-\u52a8\u753b\\kazumi_stream_") == 0, "Unicode temp path");
      Require(launches == 1 && deletes == 0, "successful captured_playlist retained for consumer");
    } else {
      Require(!result.success && result.error == errors[failure], "failure propagates as channel error");
      Require(result.system_error == system_errors[failure], "original system error survives cleanup");
      Require(launches == (failure == 7 ? 1 : 0), "no launch after file failure");
      Require(deletes == (failure >= 4 ? 1 : 0), "failed captured_playlist cleanup");
      Require(closes == (failure >= 4 ? 1 : 0), "created handle closed");
    }
    std::cout << "PASS scenario " << failure << '\n';
  }
  failure = 0;
  const EncodableValue scalar(7), missing(EncodableMap{});
  for (const auto* value : {static_cast<const EncodableValue*>(nullptr), &scalar, &missing}) {
    const auto result = Query(value);
    Require(result.error == "InvalidArguments" && creates == 0, "invalid argument shape");
    std::cout << "PASS invalid argument shape\n";
  }
  for (const auto& value : {EncodableValue(), EncodableValue(7), EncodableValue(false),
       EncodableValue(""), EncodableValue(std::string("a\0b", 3)),
       EncodableValue("https://example.com/\nother"), EncodableValue("https://example.com/\rother")}) {
    const EncodableValue bad(EncodableMap{{EncodableValue("url"), value}});
    const auto result = Query(&bad);
    Require(result.error == "InvalidArguments" && creates == 0, "invalid URL rejected before I/O");
    std::cout << "PASS invalid URL\n";
  }
}
'''

@unittest.skipUnless(os.name == 'nt' and shutil.which('cl'), 'Requires Windows and MSVC cl')
class WindowsExternalPlayerTest(unittest.TestCase):
    def test_production_failure_paths(self):
        source = (ROOT / 'windows/runner/flutter_window.cpp').read_text(encoding='utf-8')
        start = source.index('      const auto* arguments =', source.index('compare("openWithMime")'))
        end = source.index('    } else {\n      result->NotImplemented();', start)
        folder = ROOT / 'tmp/r19-fix'
        folder.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='native-', dir=folder) as temporary:
            work = Path(temporary)
            cpp = work / 'external_test.cpp'
            cpp.write_text(HARNESS.replace('// HANDLER', source[start:end]), encoding='utf-8')
            subprocess.run(['cl', '/nologo', '/std:c++17', '/EHsc', '/W4', '/WX', '/utf-8',
                '/DUNICODE', '/D_UNICODE',
                f'/I{ROOT / "windows/runner"}',
                f'/I{ROOT / "windows/flutter/ephemeral/cpp_client_wrapper/include"}', str(cpp),
                f'/Fe:{work / "external_test.exe"}', f'/Fo:{work / "external_test.obj"}'], cwd=work, check=True)
            subprocess.run([str(work / 'external_test.exe')], cwd=work, check=True)

if __name__ == '__main__':
    unittest.main(verbosity=2)
