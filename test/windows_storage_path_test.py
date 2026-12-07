"""Compile the production storage handler in isolation; run from a VS developer shell."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]

HARNESS = r'''
#include <windows.h>
#include <flutter/encodable_value.h>
#include <flutter/method_call.h>
#include <cstdint>
#include <iostream>
#include <memory>
#include <string>

using flutter::EncodableMap;
using flutter::EncodableValue;
std::wstring queried;
bool use_real_api = false;
bool api_success = true;
unsigned long long fixture_bytes = 53687091200ULL;

BOOL ProbeDiskFreeSpaceExW(LPCWSTR path, PULARGE_INTEGER available,
                           PULARGE_INTEGER total, PULARGE_INTEGER free) {
  queried = path;
  if (use_real_api) return GetDiskFreeSpaceExW(path, available, total, free);
  available->QuadPart = fixture_bytes;
  return api_success ? TRUE : FALSE;
}

struct Result {
  int replies = 0;
  int64_t value = -2;
  void Success(const EncodableValue& response) {
    ++replies;
    value = std::get<int64_t>(response);
  }
};

void Invoke(const EncodableValue* input, Result* result) {
  flutter::MethodCall<> call("getAvailableStorage",
      input ? std::make_unique<EncodableValue>(*input) : nullptr);
// PRODUCTION_HANDLER
}

void Require(bool condition, const char* message) {
  if (!condition) {
    std::cerr << "FAIL " << message << '\n';
    std::exit(1);
  }
}

Result QueryValue(const EncodableValue* input) {
  queried.clear();
  Result result;
  Invoke(input, &result);
  Require(result.replies == 1, "handler must return exactly once");
  return result;
}

Result QueryPath(const std::string& path) {
  const EncodableValue input(EncodableMap{
      {EncodableValue("path"), EncodableValue(path)}});
  return QueryValue(&input);
}

void Valid(const char* name, const std::string& input,
           const std::wstring& expected) {
  const auto result = QueryPath(input);
  Require(queried == expected, name);
  Require(result.value == static_cast<int64_t>(fixture_bytes), name);
  std::cout << "PASS " << name << '\n';
}

void Invalid(const char* name, const EncodableValue* input) {
  const auto result = QueryValue(input);
  Require(result.value == -1 && queried.empty(), name);
  std::cout << "PASS " << name << '\n';
}

std::string Utf8(const std::wstring& input) {
  const int length = WideCharToMultiByte(CP_UTF8, 0, input.c_str(), -1,
                                        nullptr, 0, nullptr, nullptr);
  Require(length > 0, "encode fixture path");
  std::string result(length, '\0');
  WideCharToMultiByte(CP_UTF8, 0, input.c_str(), -1,
                      result.data(), length, nullptr, nullptr);
  result.resize(length - 1);
  return result;
}

int wmain(int argc, wchar_t** argv) {
  Valid("drive directory", R"(D:\downloads\episode)", L"D:\\downloads\\episode\\");
  Valid("drive root", R"(D:\)", L"D:\\");
  Valid("UNC share root", R"(\\server\share)", L"\\\\server\\share\\");
  Valid("UNC directory", R"(\\server\share\downloads)", L"\\\\server\\share\\downloads\\");
  Valid("mounted directory", R"(D:\mounted-volume\downloads)", L"D:\\mounted-volume\\downloads\\");
  Valid("extended drive", R"(\\?\D:\downloads)", L"\\\\?\\D:\\downloads\\");
  Valid("extended UNC", R"(\\?\UNC\server\share\downloads)", L"\\\\?\\UNC\\server\\share\\downloads\\");
  Valid("volume GUID", R"(\\?\Volume{11111111-1111-1111-1111-111111111111}\downloads)",
        L"\\\\?\\Volume{11111111-1111-1111-1111-111111111111}\\downloads\\");
  Valid("forward separators", "D:/downloads/episode/", L"D:\\downloads\\episode\\");
  Valid("UNC forward separators", "//server/share/downloads", L"\\\\server\\share\\downloads\\");
  Valid("Unicode and non-BMP", u8"D:\\动画\\下载😀", L"D:\\动画\\下载😀\\");

  Invalid("null arguments", nullptr);
  const EncodableValue scalar(7);
  Invalid("non-map arguments", &scalar);
  const EncodableValue missing(EncodableMap{});
  Invalid("missing path", &missing);
  for (const auto& value : {EncodableValue(), EncodableValue(7),
                            EncodableValue(false), EncodableValue(EncodableMap{})}) {
    const EncodableValue input(EncodableMap{{EncodableValue("path"), value}});
    Invalid("wrong path type", &input);
  }
  for (const auto& path : {std::string(), std::string("D:\\a\0hidden", 11),
                           std::string("\xc3\x28", 2)}) {
    const EncodableValue input(EncodableMap{{EncodableValue("path"), EncodableValue(path)}});
    Invalid("empty, NUL or invalid UTF-8", &input);
  }
  api_success = false;
  Require(QueryPath("D:\\missing").value == -1, "API failure returns -1");
  std::cout << "PASS API failure returns -1\n";
  api_success = true;
  fixture_bytes = 6ULL * 1024 * 1024 * 1024;
  Require(QueryPath("D:\\downloads").value == static_cast<int64_t>(fixture_bytes),
          "64-bit available bytes");
  std::cout << "PASS 64-bit available bytes\n";

  Require(argc == 2, "local fixture argument");
  use_real_api = true;
  const std::wstring directory(argv[1]);
  for (const auto& path : {directory, std::wstring(L"\\\\?\\") + directory}) {
    const auto result = QueryPath(Utf8(path));
    Require(queried == path + L"\\", "real API receives full Unicode directory");
    Require(result.value > 0, "real API queries existing directory");
    std::cout << "PASS real Unicode directory API, available=" << result.value << '\n';
  }
  Require(QueryPath(Utf8(directory + L"\\missing-directory")).value == -1,
          "nonexistent target must not fall back to root");
  std::cout << "PASS real nonexistent target returns -1\n";
  return 0;
}
'''


@unittest.skipUnless(os.name == 'nt' and shutil.which('cl'),
                     'Requires Windows and MSVC cl in PATH')
class WindowsStoragePathTest(unittest.TestCase):
    def test_production_handler(self):
        source = (ROOT / 'windows/runner/flutter_window.cpp').read_text(encoding='utf-8')
        start = source.index('      const auto* arguments =',
                             source.index('void FlutterWindow::RegisterStorageChannel'))
        end = source.index('    } else {\n      result->NotImplemented();', start)
        block = source[start:end]
        # Only the capacity call is intercepted; Flutter types and UTF conversion are real.
        block = block.replace('GetDiskFreeSpaceExW(', 'ProbeDiskFreeSpaceExW(')
        output_root = ROOT / 'tmp/r18-fix'
        output_root.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix='native-', dir=output_root) as temporary:
            work = Path(temporary)
            fixture = work / '动画下载😀'
            fixture.mkdir()
            cpp = work / 'storage_test.cpp'
            cpp.write_text(HARNESS.replace('// PRODUCTION_HANDLER', block), encoding='utf-8')
            include = ROOT / 'windows/flutter/ephemeral/cpp_client_wrapper/include'
            subprocess.run(['cl', '/nologo', '/std:c++17', '/EHsc', '/W4', '/WX',
                            '/utf-8', f'/I{include}', str(cpp),
                            f'/Fe:{work / "storage_test.exe"}', f'/Fo:{work / "storage_test.obj"}'],
                           cwd=work, check=True)
            subprocess.run([str(work / 'storage_test.exe'), str(fixture)],
                           cwd=work, check=True)


if __name__ == '__main__':
    unittest.main(verbosity=2)
