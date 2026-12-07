// This file is a part of Kazumi
// (https://github.com/Predidit/Kazumi).
//
// Copyright © 2024 Predidit
// All rights reserved.
// Use of this source code is governed by GPLv3 license that can be found in the
// LICENSE file.

#include <windows.h>
#include <shellapi.h>
#include <random>
#include <string>
#include "external_player_utils.h"

ExternalPlayerResult ExternalPlayerUtils::OpenWithPlayer(const std::string& url) {
    wchar_t tempPath[MAX_PATH];
    const DWORD length = GetTempPathW(MAX_PATH, tempPath);
    if (length == 0) return {"TempDirectoryFailed", GetLastError()};
    if (length >= MAX_PATH) return {"TempDirectoryFailed", ERROR_INSUFFICIENT_BUFFER};

    std::random_device rd;
    std::mt19937 eng(rd());
    std::uniform_int_distribution<> distr(10000000, 99999999);
    const std::wstring tempFile = std::wstring(tempPath) + L"kazumi_stream_" +
        std::to_wstring(distr(eng)) + L".m3u8";
    const HANDLE file = CreateFileW(tempFile.c_str(), GENERIC_WRITE, 0, nullptr,
                                    CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return {"PlaylistCreateFailed", GetLastError()};

    const std::string playlist = "#EXTM3U\n" + url + "\n";
    DWORD written = 0;
    const bool writeOk = playlist.size() <= MAXDWORD &&
        WriteFile(file, playlist.data(), static_cast<DWORD>(playlist.size()),
                  &written, nullptr);
    const DWORD writeError = playlist.size() > MAXDWORD ? ERROR_FILE_TOO_LARGE :
        (!writeOk ? GetLastError() :
         (written == playlist.size() ? ERROR_SUCCESS : ERROR_WRITE_FAULT));
    const bool closeOk = CloseHandle(file) != FALSE;
    if (!writeOk || written != playlist.size() || !closeOk) {
        const DWORD error = !writeOk || written != playlist.size()
            ? writeError : GetLastError();
        DeleteFileW(tempFile.c_str());
        return {"PlaylistWriteFailed", error};
    }

    SHELLEXECUTEINFOW execInfo = {};
    execInfo.cbSize = sizeof(execInfo);
    execInfo.fMask = SEE_MASK_INVOKEIDLIST;
    execInfo.lpVerb = L"openas";
    execInfo.lpFile = tempFile.c_str();
    execInfo.nShow = SW_SHOWNORMAL;
    if (!ShellExecuteExW(&execInfo)) {
        const DWORD error = GetLastError();
        DeleteFileW(tempFile.c_str());
        return {"PlayerLaunchFailed", error};
    }
    // The selected application may read the playlist after this call returns.
    return {nullptr, ERROR_SUCCESS};
}
