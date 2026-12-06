// SPDX-License-Identifier: Apache-2.0
//! What the game process holds in memory, for the render bench and the
//! memory budget check (D-128): its working set and the video memory
//! Windows counts against it.
//!
//! Godot reports its own renderer's allocations; these are the operating
//! system's and the driver's counts, which include what Godot does not see
//! (the driver's own share, shader caches, the swap chain).

/// Bytes of the process's memory, as Windows counts them.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct ProcessMemory {
    /// Working set now.
    pub working_set: u64,
    /// Largest working set so far.
    pub peak_working_set: u64,
    /// Private bytes committed.
    pub private: u64,
    /// Dedicated video memory (on the GPU) Windows counts against this
    /// process, summed over adapters, as Task Manager shows it; 0 where
    /// there is no such count (a software renderer, another OS).
    pub video_local: u64,
    /// Shared video memory (system RAM the GPU maps) counted against it.
    pub video_non_local: u64,
    /// Bytes the process has read from storage, not from the page cache
    /// (D-179); Linux only (`/proc/self/io`), 0 elsewhere.
    pub disk_read: u64,
}

#[cfg(windows)]
pub fn process_memory() -> ProcessMemory {
    use windows::Win32::System::ProcessStatus::{
        K32GetProcessMemoryInfo, PROCESS_MEMORY_COUNTERS_EX,
    };
    use windows::Win32::System::Threading::GetCurrentProcess;

    let mut out = ProcessMemory::default();
    let mut counters = PROCESS_MEMORY_COUNTERS_EX {
        cb: std::mem::size_of::<PROCESS_MEMORY_COUNTERS_EX>() as u32,
        ..Default::default()
    };
    // SAFETY: the pointer is to a local of the size passed; the pseudo
    // handle of the current process needs no closing.
    let ok = unsafe {
        K32GetProcessMemoryInfo(
            GetCurrentProcess(),
            std::ptr::addr_of_mut!(counters).cast(),
            counters.cb,
        )
    };
    if ok.as_bool() {
        out.working_set = counters.WorkingSetSize as u64;
        out.peak_working_set = counters.PeakWorkingSetSize as u64;
        out.private = counters.PrivateUsage as u64;
    }
    let (local, non_local) = video_memory();
    out.video_local = local;
    out.video_non_local = non_local;
    out
}

/// This process's video memory from the Windows counters: (dedicated,
/// shared). The first call takes about 200 ms while Windows opens the
/// counters, later ones about 0.1 ms, so the render bench makes one before
/// its clock starts (D-130). They are read on the caller's thread: a
/// thread of their own outlived the library when Godot unloaded it at
/// quit, which crashed the game on the way out.
#[cfg(windows)]
fn video_memory() -> (u64, u64) {
    (
        gpu_process_memory("Dedicated Usage"),
        gpu_process_memory("Shared Usage"),
    )
}

/// This process's video memory from the Windows "GPU Process Memory"
/// counters (what Task Manager shows), summed over adapters: `counter` is
/// "Dedicated Usage" (on the GPU) or "Shared Usage" (system RAM it maps).
/// 0 if the counters are missing, as with a software renderer.
#[cfg(windows)]
fn gpu_process_memory(counter: &str) -> u64 {
    use windows::core::{HSTRING, PCWSTR};
    use windows::Win32::System::Performance::{
        PdhAddEnglishCounterW, PdhCloseQuery, PdhCollectQueryData, PdhGetFormattedCounterArrayW,
        PdhOpenQueryW, PDH_FMT_COUNTERVALUE_ITEM_W, PDH_FMT_LARGE, PDH_MORE_DATA,
    };
    let path = HSTRING::from(format!(
        "\\GPU Process Memory(pid_{}_*)\\{counter}",
        std::process::id()
    ));
    let mut total = 0u64;
    // SAFETY: the query and counter handles are used only here and the
    // query is closed on every path; the item buffer is sized as PDH asks.
    unsafe {
        let mut query = 0isize;
        if PdhOpenQueryW(PCWSTR::null(), 0, &mut query) != 0 {
            return 0;
        }
        let mut handle = 0isize;
        if PdhAddEnglishCounterW(query, &path, 0, &mut handle) == 0
            && PdhCollectQueryData(query) == 0
        {
            let (mut size, mut count) = (0u32, 0u32);
            if PdhGetFormattedCounterArrayW(handle, PDH_FMT_LARGE, &mut size, &mut count, None)
                == PDH_MORE_DATA
            {
                let n =
                    (size as usize).div_ceil(std::mem::size_of::<PDH_FMT_COUNTERVALUE_ITEM_W>());
                let mut items = vec![PDH_FMT_COUNTERVALUE_ITEM_W::default(); n.max(1)];
                if PdhGetFormattedCounterArrayW(
                    handle,
                    PDH_FMT_LARGE,
                    &mut size,
                    &mut count,
                    Some(items.as_mut_ptr()),
                ) == 0
                {
                    for item in items.iter().take(count as usize) {
                        total += item.FmtValue.Anonymous.largeValue.max(0) as u64;
                    }
                }
            }
        }
        PdhCloseQuery(query);
    }
    total
}

/// Linux and others with `/proc` (D-160): resident set now (VmRSS) and its
/// peak (VmHWM) as the working set and its peak; no video memory count.
#[cfg(not(windows))]
pub fn process_memory() -> ProcessMemory {
    let mut out = ProcessMemory::default();
    if let Ok(status) = std::fs::read_to_string("/proc/self/status") {
        out.working_set = proc_kib(&status, "VmRSS:");
        out.peak_working_set = proc_kib(&status, "VmHWM:");
        out.private = proc_kib(&status, "RssAnon:");
    }
    // The game's own count (D-179): the startup check read it from outside
    // and got 0, as it found a wrapper process or none.
    if let Ok(io) = std::fs::read_to_string("/proc/self/io") {
        out.disk_read = io
            .lines()
            .find_map(|l| l.strip_prefix("read_bytes:"))
            .and_then(|v| v.trim().parse::<u64>().ok())
            .unwrap_or(0);
    }
    out
}

/// A `/proc/self/status` field given in kB, in bytes; 0 if missing.
#[cfg(not(windows))]
fn proc_kib(status: &str, key: &str) -> u64 {
    status
        .lines()
        .find_map(|l| l.strip_prefix(key))
        .and_then(|v| v.split_whitespace().next())
        .and_then(|n| n.parse::<u64>().ok())
        .map_or(0, |k| k * 1024)
}
