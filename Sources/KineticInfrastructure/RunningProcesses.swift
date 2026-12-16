import Darwin

/// Finds processes by executable name, without needing AppKit.
public enum RunningProcesses {
    public static func identifiers(named name: String) -> [pid_t] {
        identifiers(named: name, list: proc_listallpids)
    }

    static func identifiersForCurrentUser(
        named name: String,
        listPIDs: (UInt32, UInt32, UnsafeMutableRawPointer?, Int32) -> Int32 = proc_listpids,
        processName: (pid_t) -> String? = processName(of:)
    ) -> [pid_t] {
        let uid = getuid()
        return identifiers(named: name, list: { buffer, bytes in
            listPIDs(UInt32(PROC_UID_ONLY), uid, buffer, bytes) / Int32(MemoryLayout<pid_t>.stride)
        }, processName: processName)
    }

    private static func identifiers(
        named name: String, list: (UnsafeMutableRawPointer?, Int32) -> Int32,
        processName: (pid_t) -> String? = processName(of:)
    ) -> [pid_t] {
        let capacity = list(nil, 0)
        guard capacity > 0 else { return [] }

        var identifiers = [pid_t](repeating: 0, count: Int(capacity))
        let bytes = Int32(identifiers.count * MemoryLayout<pid_t>.size)
        let count = list(&identifiers, bytes)
        guard count > 0 else { return [] }

        return identifiers.prefix(Int(count)).filter { processName($0) == name }
    }

    private static func processName(of identifier: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 256)
        guard proc_name(identifier, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }
}
