import AppKit

enum FinderQueryError: Error, Equatable {
    /// The person hasn't allowed Nimbus to control Finder.
    case notPermitted
    /// Finder didn't answer, or answered with an error.
    case failed(Int)
}

/// Asks Finder which folders its windows show, with one Apple event:
/// `URL of target of every Finder window`. Built by hand because
/// `NSAppleScript` only runs on the main thread, and a stalled Finder must
/// not stall Nimbus.
struct FinderWindowQuery: Sendable {
    private static let finderBundleID = "com.apple.finder"
    private static let timeout: TimeInterval = 5
    /// `errAEEventNotPermitted`.
    private static let notPermittedCode = -1743
    /// `errAENoSuchObject`: Finder's answer when it has no window at all.
    private static let noSuchObjectCode = -1728

    private let queue = DispatchQueue(label: "app.casavargas.nimbus.finder-query")

    func openFolders() async throws -> [URL] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderBundleID).isEmpty else {
            return []
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result { try Self.send() })
            }
        }
    }

    private static func send() throws -> [URL] {
        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: AEEventClass(kAECoreSuite),
            eventID: AEEventID(kAEGetData),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: finderBundleID),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(urlsOfWindowTargets(), forKeyword: AEKeyword(keyDirectObject))
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply], timeout: timeout)
        } catch {
            return try folders(afterErrorCode: (error as NSError).code)
        }
        if let code = reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value, code != 0 {
            return try folders(afterErrorCode: Int(code))
        }
        guard let list = reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject)) else { return [] }
        return urls(in: list)
    }

    /// No window is no folders; any other error is the caller's to handle.
    static func folders(afterErrorCode code: Int) throws -> [URL] {
        switch code {
        case noSuchObjectCode: return []
        case notPermittedCode: throw FinderQueryError.notPermitted
        default: throw FinderQueryError.failed(code)
        }
    }

    /// Finder answers with a list, or with a single string for one window.
    /// Windows without a folder (search results) have no URL and are skipped.
    static func urls(in reply: NSAppleEventDescriptor) -> [URL] {
        let items = reply.descriptorType == DescType(typeAEList)
            ? (0..<reply.numberOfItems).compactMap { reply.atIndex($0 + 1) }
            : [reply]
        return items.compactMap(\.stringValue).compactMap(URL.init(string:)).filter(\.isFileURL)
    }

    static func urlsOfWindowTargets() -> NSAppleEventDescriptor {
        // Finder's codes: `brow` Finder window, `fvtg` target, `pURL` URL.
        var all = OSType(kAEAll)
        let everyWindow = specifier(
            desiredClass: code("brow"),
            form: OSType(formAbsolutePosition),
            data: NSAppleEventDescriptor(descriptorType: DescType(typeAbsoluteOrdinal),
                                         bytes: &all, length: MemoryLayout<OSType>.size)!,
            container: .null()
        )
        let targets = property(code("fvtg"), of: everyWindow)
        return property(code("pURL"), of: targets)
    }

    private static func property(_ name: OSType, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        specifier(desiredClass: OSType(typeProperty), form: OSType(formPropertyID),
                  data: NSAppleEventDescriptor(typeCode: name), container: container)
    }

    private static func specifier(desiredClass: OSType, form: OSType, data: NSAppleEventDescriptor,
                                  container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: desiredClass), forKeyword: AEKeyword(keyAEDesiredClass))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: form), forKeyword: AEKeyword(keyAEKeyForm))
        record.setDescriptor(data, forKeyword: AEKeyword(keyAEKeyData))
        record.setDescriptor(container, forKeyword: AEKeyword(keyAEContainer))
        return record.coerce(toDescriptorType: DescType(typeObjectSpecifier))!
    }

    private static func code(_ text: String) -> OSType {
        text.utf8.reduce(0) { $0 << 8 | OSType($1) }
    }
}
