import Carbon.HIToolbox

/// Carbon 全局快捷键：无需辅助功能权限。每个注册项使用独立 HotKey ID。
enum GlobalHotKey {

    private static var hotKeyRefs: [UInt32: EventHotKeyRef] = [:]
    private static var handlerInstalled = false

    @discardableResult
    static func replaceRegistrations(_ registrations: [(id: UInt32, shortcut: AppShortcut)],
                                     onAction: @escaping (UInt32) -> Void) -> [UInt32] {
        onActionHandler = onAction
        for (_, ref) in hotKeyRefs {
            UnregisterEventHotKey(ref)
        }
        hotKeyRefs.removeAll()
        installEventHandlerIfNeeded()

        var failedIDs: [UInt32] = []
        for registration in registrations {
            let hotKeyID = EventHotKeyID(signature: OSType(0x50494E42), id: registration.id)
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(registration.shortcut.keyCode),
                registration.shortcut.carbonModifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                hotKeyRefs[registration.id] = ref
            } else {
                failedIDs.append(registration.id)
                NSLog("GlobalHotKey: register failed id=\(registration.id) status=\(status)")
            }
        }
        return failedIDs
    }

    private static var onActionHandler: ((UInt32) -> Void)?

    private static func installEventHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), pinbarHotKeyEventHandler,
                            1, &eventType, nil, nil)
        handlerInstalled = true
    }

    fileprivate static func handleHotKey(id: UInt32) {
        onActionHandler?(id)
    }
}

private func pinbarHotKeyEventHandler(_ nextHandler: EventHandlerCallRef?,
                                      _ event: EventRef?,
                                      _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    var hotKeyID = EventHotKeyID()
    var actualSize = 0
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        &actualSize,
        &hotKeyID
    )
    guard status == noErr else { return status }
    let id = hotKeyID.id
    DispatchQueue.main.async { GlobalHotKey.handleHotKey(id: id) }
    return noErr
}
