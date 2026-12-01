import Carbon.HIToolbox

/// 全局快捷键（对标 MenubarX 显示/隐藏 ^X）：Carbon HotKey，无需辅助功能权限
enum GlobalHotKey {

    static var onToggle: (() -> Void)?

    private static var hotKeyRef: EventHotKeyRef?

    static func register() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                      eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, _, _ in
            DispatchQueue.main.async {
                GlobalHotKey.onToggle?()
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), callback, 1, &eventType, nil, nil)

        var hotKeyID = EventHotKeyID(signature: OSType(0x50494E42),  // 'PINB'
                                     id: 1)
        RegisterEventHotKey(UInt32(kVK_ANSI_X), UInt32(controlKey),
                            hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
    }
}
