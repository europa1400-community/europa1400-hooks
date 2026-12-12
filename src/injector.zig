const std = @import("std");
const windows = std.os.windows;

const kernel32 = struct {
    extern "kernel32" fn VirtualAllocEx(
        hProcess: windows.HANDLE,
        lpAddress: ?*anyopaque,
        dwSize: usize,
        flAllocationType: u32,
        flProtect: u32,
    ) callconv(.winapi) ?*anyopaque;

    extern "kernel32" fn VirtualFreeEx(
        hProcess: windows.HANDLE,
        lpAddress: *anyopaque,
        dwSize: usize,
        dwFreeType: u32,
    ) callconv(.winapi) windows.BOOL;

    extern "kernel32" fn WriteProcessMemory(
        hProcess: windows.HANDLE,
        lpBaseAddress: *anyopaque,
        lpBuffer: *const anyopaque,
        nSize: usize,
        lpNumberOfBytesWritten: ?*usize,
    ) callconv(.winapi) windows.BOOL;

    extern "kernel32" fn CreateRemoteThread(
        hProcess: windows.HANDLE,
        lpThreadAttributes: ?*windows.SECURITY_ATTRIBUTES,
        dwStackSize: usize,
        lpStartAddress: *const windows.THREAD_START_ROUTINE,
        lpParameter: *anyopaque,
        dwCreationFlags: u32,
        lpThreadId: ?*u32,
    ) callconv(.winapi) ?windows.HANDLE;

    extern "kernel32" fn ResumeThread(hThread: windows.HANDLE) callconv(.winapi) u32;
    extern "kernel32" fn GetModuleHandleW(lpModuleName: windows.LPCWSTR) callconv(.winapi) ?windows.HMODULE;
    extern "kernel32" fn GetProcAddress(hModule: windows.HMODULE, lpProcName: windows.LPCSTR) callconv(.winapi) ?windows.FARPROC;
};

const MEM_COMMIT: u32 = 0x1000;
const MEM_RESERVE: u32 = 0x2000;
const MEM_RELEASE: u32 = 0x8000;
const PAGE_READWRITE: u32 = 0x04;

pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());

    if (args.len < 5) {
        const program = if (args.len > 0) args[0] else "injector.exe";
        std.debug.print("Usage: {s} <GameExePath> <server.dll> <hook_*.dll> [...]\n", .{program});
        return;
    }

    const target_exe = args[1];
    const server_dll = args[4];

    const wide_path = try std.unicode.utf8ToUtf16LeAllocZ(allocator, target_exe);
    defer allocator.free(wide_path);

    var si: windows.STARTUPINFOW = std.mem.zeroes(windows.STARTUPINFOW);
    si.cb = @sizeOf(windows.STARTUPINFOW);
    var pi: windows.PROCESS.INFORMATION = undefined;

    std.debug.print("[Injector] Launching process suspended: {s}\n", .{target_exe});

    if (!windows.kernel32.CreateProcessW(
        wide_path.ptr,
        null,
        null,
        null,
        .FALSE,
        .{ .create_suspended = true, .create_new_console = true },
        null,
        null,
        &si,
        &pi,
    ).toBool()) {
        std.log.err("CreateProcessW failed ({t})", .{windows.GetLastError()});
        return error.CreateProcessFailed;
    }

    defer cleanup(pi.hThread, pi.hProcess);

    injectDll(pi.hProcess, server_dll, allocator) catch |e| {
        std.debug.print("  Injection failed: {}\\n", .{e});
        return;
    };

    for (args[3..]) |hook| {
        injectDll(pi.hProcess, hook, allocator) catch |e| {
            std.debug.print("  Injection failed: {}\\n", .{e});
            return;
        };
    }

    std.debug.print("[Injector] Resuming process\n", .{});
    _ = kernel32.ResumeThread(pi.hThread);
}

fn injectDll(hProc: windows.HANDLE, dllPath: []const u8, allocator: std.mem.Allocator) !void {
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(allocator, dllPath);
    defer allocator.free(wide);

    const len_bytes = wide.len * 2;
    const remote_mem = kernel32.VirtualAllocEx(hProc, null, len_bytes, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE) orelse return error.AllocFailed;

    const wrote = kernel32.WriteProcessMemory(hProc, remote_mem, wide.ptr, len_bytes, null);
    if (!wrote.toBool()) return error.WriteFailed;

    const hModule = kernel32.GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("kernel32.dll")) orelse return error.ModuleNotFound;
    const loadLibW = kernel32.GetProcAddress(hModule, "LoadLibraryW") orelse return error.SymbolNotFound;

    const thread = kernel32.CreateRemoteThread(hProc, null, 0, @ptrCast(loadLibW), remote_mem, 0, null) orelse return error.RemoteThreadFailed;

    if (windows.ntdll.NtWaitForSingleObject(thread, .FALSE, null) != .SUCCESS) return error.WaitFailed;
    windows.CloseHandle(thread);
    _ = kernel32.VirtualFreeEx(hProc, remote_mem, 0, MEM_RELEASE);
}

fn cleanup(hThread: windows.HANDLE, hProc: windows.HANDLE) void {
    windows.CloseHandle(hThread);
    windows.CloseHandle(hProc);
}
