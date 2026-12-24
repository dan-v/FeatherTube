import Carbon.HIToolbox

/// ⌃⌥Space from any app, through Carbon, which needs no Accessibility permission. Held only while the floating player is open.
@MainActor
final class FloatingHotKey {
    private static let signature: OSType = 0x46_4C_50_52   // "FLPR"
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var perform: (() -> Void)?
    var isHeld: Bool { ref != nil }

    func register(_ perform: @escaping () -> Void) {
        guard handler == nil else { return }
        self.perform = perform
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == FloatingHotKey.signature, let context else { return OSStatus(eventNotHandledErr) }
            let hotKey = Unmanaged<FloatingHotKey>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.perform?() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        // Another app may already hold it; then it stays theirs.
        RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), EventHotKeyID(signature: Self.signature, id: 1), GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
        ref = nil; handler = nil; perform = nil
    }
}
