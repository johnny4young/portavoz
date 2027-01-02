import Darwin
#if os(iOS)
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
        // proc_pid_rusage is private on iOS, and nothing public replaces the extended counters.
        guard !extendedCounters else { throw ReadError.unavailable }
        return try currentFromTaskInfo()
        #endif
    }

    /// Compiled on every platform so the macOS tests can check the units iOS reads.
    static func currentFromTaskInfo() throws -> Self {
        var times = task_absolutetime_info_data_t()
        var memory = task_vm_info_data_t()
        try readTaskInfo(TASK_ABSOLUTETIME_INFO, into: &times)
        try readTaskInfo(TASK_VM_INFO, into: &memory)
        let cpu = times.total_user.addingReportingOverflow(times.total_system)
        guard !cpu.overflow, memory.phys_footprint > 0 else { throw ReadError.unavailable }
        return Self(
            cpuAbsoluteTime: cpu.partialValue,
            physicalFootprintBytes: memory.phys_footprint,
            energyNanojoules: nil,
            diskReadBytes: nil,
            diskWrittenBytes: nil,
            lifetimeMaxPhysicalFootprintBytes: nil)
    }

    private static func readTaskInfo<Info>(_ flavor: Int32, into info: inout Info) throws {
        let capacity = MemoryLayout<Info>.size / MemoryLayout<integer_t>.size
        var count = mach_msg_type_number_t(capacity)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(flavor), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { throw ReadError.unavailable }
    }

    /// Bytes left before iOS ends the process for memory use; 0 means the limit is reached.
    /// Nil where there is no per-app limit: macOS and the Simulator.
    public static func availableMemoryBytes() -> UInt64? {
        #if os(iOS) && !targetEnvironment(simulator)
        UInt64(os_proc_available_memory())
        #else
        nil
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
}
