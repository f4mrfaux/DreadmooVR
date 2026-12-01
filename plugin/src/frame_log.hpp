// Read-only frame-time recorder. Two CSV files per game session in the UEVR profile folder:
//   dreadmoorvr_perf_<stamp>_ticks.csv   one row per game-thread tick
//   dreadmoorvr_perf_<stamp>_frames.csv  one row per SteamVR compositor frame
// OpenVR calls used: IVRCompositor::GetFrameTimings and GetCumulativeStats (openvr.h), both queries.
// Rows are buffered and written every kPollMs. That period is deliberately not a multiple of the
// scripts' 0.25 s scans, so the recorder cannot pass for one of them; its own cost is in log_us.
// Game thread only.
#pragma once
#include <Windows.h>

#include <chrono>
#include <cstdio>
#include <filesystem>
#include <fstream>
#include <string>

#include "openvr.h"
#include "core.hpp"

namespace dvr {

class FrameLog {
public:
    static constexpr int kPollMs = 730;
    static constexpr uint32_t kFrames = 128;
    static constexpr size_t kCap = 64u * 1024 * 1024;  // per file

    bool open(const std::filesystem::path& dir, vr::IVRCompositor* compositor) {
        SYSTEMTIME t{};
        GetLocalTime(&t);
        char stamp[32];
        snprintf(stamp, sizeof(stamp), "%04u%02u%02u_%02u%02u%02u", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
        m_stamp = stamp;
        m_ticks.open(dir / ("dreadmoorvr_perf_" + m_stamp + "_ticks.csv"), std::ios::binary);
        m_frames.open(dir / ("dreadmoorvr_perf_" + m_stamp + "_frames.csv"), std::ios::binary);
        if (!m_ticks || !m_frames) return false;
        m_compositor = compositor;
        m_ticks << "epoch_ms,gap_us,tick_us,log_us\n";
        m_frames << "poll_epoch_ms,newest,frame,system_s,presents,mispresented,dropped,reproj_flags,pre_gpu_ms,post_gpu_ms,"
                    "total_gpu_ms,comp_gpu_ms,comp_cpu_ms,comp_idle_ms,client_interval_ms,present_cpu_ms,wait_present_ms,"
                    "submit_ms,wgp_called_ms,poses_ready_ms,frame_ready_ms\n";
        m_open = true;
        return true;
    }

    void begin_tick() {
        if (!m_open) return;
        const auto now = Clock::now();
        m_gap_us = m_have_begin ? us(now - m_begin) : 0;
        m_begin = now;
        m_have_begin = true;
        m_in_tick = true;
    }

    // Returns a one-line status to log, at most every 30 s; empty otherwise.
    std::string end_tick() {
        if (!m_open || !m_in_tick) return {};
        m_in_tick = false;
        const auto now = Clock::now();
        char row[96];
        snprintf(row, sizeof(row), "%lld,%lld,%lld,%lld\n", epoch_ms(), m_gap_us, us(now - m_begin), m_log_us);
        m_buf += row;
        m_log_us = 0;
        if (now - m_last_poll < std::chrono::milliseconds(kPollMs)) return {};
        m_last_poll = now;
        std::string status = poll(now);
        m_log_us = us(Clock::now() - now);  // reported on the next tick's row
        return status;
    }

private:
    using Clock = std::chrono::steady_clock;
    static long long us(Clock::duration d) { return std::chrono::duration_cast<std::chrono::microseconds>(d).count(); }
    static long long epoch_ms() {
        return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::system_clock::now().time_since_epoch()).count();
    }

    std::string poll(Clock::time_point now) {
        if (m_tick_budget.allow(m_buf.size())) { m_ticks << m_buf; m_ticks.flush(); }
        m_buf.clear();
        if (m_compositor == nullptr) return {};
        // Only the first entry's m_nSize has to be set (openvr.h, GetFrameTimings).
        m_timing[0].m_nSize = sizeof(vr::Compositor_FrameTiming);
        const uint32_t n = m_compositor->GetFrameTimings(m_timing, kFrames);
        if (n > 0 && n <= kFrames) {
            const uint32_t newest = m_timing[n - 1].m_nFrameIndex;
            const long long at = epoch_ms();
            std::string out;
            char row[512];
            for (uint32_t i = 0; i < n; ++i) {
                const auto& f = m_timing[i];
                if (!m_cursor.take(f.m_nFrameIndex, newest)) continue;
                snprintf(row, sizeof(row),
                    "%lld,%u,%u,%.6f,%u,%u,%u,%u,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f\n",
                    at, newest, f.m_nFrameIndex, f.m_flSystemTimeInSeconds, f.m_nNumFramePresents, f.m_nNumMisPresented,
                    f.m_nNumDroppedFrames, f.m_nReprojectionFlags, f.m_flPreSubmitGpuMs, f.m_flPostSubmitGpuMs,
                    f.m_flTotalRenderGpuMs, f.m_flCompositorRenderGpuMs, f.m_flCompositorRenderCpuMs,
                    f.m_flCompositorIdleCpuMs, f.m_flClientFrameIntervalMs, f.m_flPresentCallCpuMs,
                    f.m_flWaitForPresentCpuMs, f.m_flSubmitFrameMs, f.m_flWaitGetPosesCalledMs, f.m_flNewPosesReadyMs,
                    f.m_flNewFrameReadyMs);
                out += row;
                ++m_frames_written;
            }
            if (m_frame_budget.allow(out.size())) { m_frames << out; m_frames.flush(); }
        }
        if (now - m_last_status < std::chrono::seconds(30)) return {};
        m_last_status = now;
        vr::Compositor_CumulativeStats s{};
        m_compositor->GetCumulativeStats(&s, sizeof(s));
        char line[256];
        snprintf(line, sizeof(line),
            "perf %s: frames written %zu, last poll returned %u; SteamVR totals pid=%u presents=%u dropped=%u reprojected=%u",
            m_stamp.c_str(), m_frames_written, n, s.m_nPid, s.m_nNumFramePresents, s.m_nNumDroppedFrames, s.m_nNumReprojectedFrames);
        return line;
    }

    bool m_open{false}, m_have_begin{false}, m_in_tick{false};
    std::string m_stamp, m_buf;
    std::ofstream m_ticks, m_frames;
    vr::IVRCompositor* m_compositor{nullptr};
    vr::Compositor_FrameTiming m_timing[kFrames]{};
    FrameCursor m_cursor{4};
    ByteBudget m_tick_budget{kCap}, m_frame_budget{kCap};
    Clock::time_point m_begin{}, m_last_poll{}, m_last_status{};
    long long m_gap_us{0}, m_log_us{0};
    size_t m_frames_written{0};
};

} // namespace dvr
