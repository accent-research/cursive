import Darwin
import os

/// The process's physical memory footprint: the number iOS compares against the keyboard
/// extension's memory limit (what Xcode's memory gauge shows).
public enum MemoryFootprint {
    public static func megabytes() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / 1_048_576
    }

    /// What the system says this process may still allocate before hitting its limit.
    public static func availableMegabytes() -> Double {
        Double(os_proc_available_memory()) / 1_048_576
    }
}
