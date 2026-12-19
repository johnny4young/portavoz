import Darwin
#if os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)
import os
#endif

/// Read-only, on-demand counters for this process only. No process identity,
/// paths or other applications' resource usage cross this platform boundary.
public struct OwnProcessResourceUsage: Equatable, Sendable {
    public let cpuAbsoluteTime: UInt64
    public let physicalFootprintBytes: UInt64
    public let energyNanojoules: UInt64?
    public let diskReadBytes: UInt64?
    public let diskWrittenBytes: UInt64?
    public let lifetimeMaxPhysicalFootprintBytes: UInt64?

    public enum ReadError: Error { case unavailable }

    /// The stable V0 prefix works on the deployment floor. Extended benchmark
    /// counters explicitly retain the current flavor and fail if unsupported.
    public static func current(extendedCounters: Bool = false) throws -> Self {
        #if os(macOS)
        var usage = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), extendedCounters ? RUSAGE_INFO_CURRENT : RUSAGE_INFO_V0, $0)
            }
        }
        let cpu = usage.ri_user_time.addingReportingOverflow(usage.ri_system_time)
        guard result == 0, !cpu.overflow else { throw ReadError.unavailable }
        return Self(
            cpuAbsoluteTime: cpu.partialValue,
            physicalFootprintBytes: usage.ri_phys_footprint,
            energyNanojoules: extendedCounters ? usage.ri_energy_nj : nil,
            diskReadBytes: extendedCounters ? usage.ri_diskio_bytesread : nil,
            diskWrittenBytes: extendedCounters ? usage.ri_diskio_byteswritten : nil,
            lifetimeMaxPhysicalFootprintBytes: extendedCounters ? usage.ri_lifetime_max_phys_footprint : nil)
        #else
        guard !extendedCounters else { throw ReadError.unavailable }
        var vmInfo = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let vmStatus = withUnsafeMutablePointer(to: &vmInfo) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let footprintBytesNeeded = (MemoryLayout<task_vm_info_data_t>.offset(of: \.phys_footprint) ?? Int.max)
            + MemoryLayout<mach_vm_size_t>.size
        let returnedBytes = Int(count) * MemoryLayout<natural_t>.size
        var resourceUsage = rusage()
        var timebase = mach_timebase_info_data_t()
        guard vmStatus == KERN_SUCCESS,
              returnedBytes >= footprintBytesNeeded,
              getrusage(RUSAGE_SELF, &resourceUsage) == 0,
              mach_timebase_info(&timebase) == KERN_SUCCESS,
              let cpuMicroseconds = Self.totalCPUMicroseconds(
                user: resourceUsage.ru_utime,
                system: resourceUsage.ru_stime),
              let cpuTicks = Self.ticks(
                microseconds: cpuMicroseconds,
                numerator: timebase.numer,
                denominator: timebase.denom)
        else {
            throw ReadError.unavailable
        }
        return Self(
            cpuAbsoluteTime: cpuTicks,
            physicalFootprintBytes: vmInfo.phys_footprint,
            energyNanojoules: nil,
            diskReadBytes: nil,
            diskWrittenBytes: nil,
            lifetimeMaxPhysicalFootprintBytes: nil)
        #endif
    }

    /// Remaining process memory budget on physical mobile Apple devices (`os_proc_available_memory`).
    /// Preserves `0` on physical devices (imminent jetsam). Returns `nil` on macOS and Simulator,
    /// where the kernel does not impose a per-app jetsam budget.
    public static func availableMemoryBytes() -> UInt64? {
        #if (os(iOS) || os(tvOS) || os(watchOS) || os(visionOS)) && !targetEnvironment(simulator)
        return UInt64(os_proc_available_memory())
        #else
        return nil
        #endif
    }

    public var cpuSeconds: Double? {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS else { return nil }
        return Self.seconds(ticks: cpuAbsoluteTime, numerator: timebase.numer, denominator: timebase.denom)
    }

    static func seconds(ticks: UInt64, numerator: UInt32, denominator: UInt32) -> Double? {
        guard numerator > 0, denominator > 0 else { return nil }
        return Double(ticks) * Double(numerator) / Double(denominator) / 1_000_000_000
    }

    static func totalCPUMicroseconds(user: timeval, system: timeval) -> UInt64? {
        guard user.tv_sec >= 0, user.tv_usec >= 0, system.tv_sec >= 0, system.tv_usec >= 0 else {
            return nil
        }
        let userSeconds = UInt64(user.tv_sec).multipliedReportingOverflow(by: 1_000_000)
        let systemSeconds = UInt64(system.tv_sec).multipliedReportingOverflow(by: 1_000_000)
        guard !userSeconds.overflow, !systemSeconds.overflow else { return nil }
        let userTotal = userSeconds.partialValue.addingReportingOverflow(UInt64(user.tv_usec))
        let systemTotal = systemSeconds.partialValue.addingReportingOverflow(UInt64(system.tv_usec))
        guard !userTotal.overflow, !systemTotal.overflow else { return nil }
        let combined = userTotal.partialValue.addingReportingOverflow(systemTotal.partialValue)
        guard !combined.overflow else { return nil }
        return combined.partialValue
    }

    static func ticks(microseconds: UInt64, numerator: UInt32, denominator: UInt32) -> UInt64? {
        guard numerator > 0, denominator > 0 else { return nil }
        let nanoseconds = microseconds.multipliedReportingOverflow(by: 1_000)
        guard !nanoseconds.overflow else { return nil }
        let scaled = nanoseconds.partialValue.multipliedFullWidth(by: UInt64(denominator))
        let divisor = UInt64(numerator)
        guard scaled.high < divisor else { return nil }
        return divisor.dividingFullWidth(scaled).quotient
    }
}
