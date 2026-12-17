import AppKit
import AVFoundation
import Speech
import ApplicationServices
import Carbon.HIToolbox

private let modifierFlags: [Int64: CGEventFlags] = [
    54: .maskCommand, 55: .maskCommand, 56: .maskShift, 60: .maskShift,
    58: .maskAlternate, 61: .maskAlternate, 59: .maskControl, 62: .maskControl,
    63: .maskSecondaryFn
]
private func keyName(_ code: Int64) -> String {
    let names: [Int64:String] = [
        54:"Right Command",55:"Left Command",56:"Left Shift",60:"Right Shift",
        58:"Left Option",61:"Right Option",59:"Left Control",62:"Right Control",63:"Fn",
        49:"Space",36:"Return",48:"Tab",53:"Escape",51:"Delete",
        122:"F1",120:"F2",99:"F3",118:"F4",96:"F5",97:"F6",98:"F7",
        100:"F8",101:"F9",109:"F10",103:"F11",111:"F12",
        0:"A",1:"S",2:"D",3:"F",4:"H",5:"G",6:"Z",7:"X",8:"C",9:"V",
        11:"B",12:"Q",13:"W",14:"E",15:"R",16:"Y",17:"T",31:"O",32:"U",
        34:"I",35:"P",37:"L",38:"J",40:"K",45:"N",46:"M"
    ]
    return names[code] ?? "Key \(code)"
}
private let tapCallback: CGEventTapCallBack = { _, type, event, context in
    guard let context = context else { return Unmanaged.passUnretained(event) }
    let app = Unmanaged<Controller>.fromOpaque(context).takeUnretainedValue()
    return app.handle(type, event) ? nil : Unmanaged.passUnretained(event)
}

final class Controller: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private var statusLabel: NSTextField?
    private var keyButton: NSButton?
    private var languagePopup: NSPopUpButton?
    private var enableButton: NSButton?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var localMonitor: Any?
    private var capturing = false
    private var keyDown = false
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var session = UUID()
    private var recording = false
    private var finishing = false
    private var bestText = ""
    private var targetPID: pid_t = 0
    private var targetElement: AXUIElement?
    private var panel: NSPanel?
    private var panelLabel: NSTextField?
    private var hideWork: DispatchWorkItem?
    private var permissionTimer: Timer?
    private var requestingPermissions = false
    private var tapFailed = false
    private var code: Int64 {
        get { UserDefaults.standard.object(forKey:"keyCode") as? Int64 ?? 61 }
        set { UserDefaults.standard.set(newValue,forKey:"keyCode") }
    }
    private var localeID: String {
        get { UserDefaults.standard.string(forKey:"locale") ?? Locale.current.identifier }
        set { UserDefaults.standard.set(newValue,forKey:"locale") }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(systemSymbolName:"waveform",accessibilityDescription:"HoldSpeak")
        let menu = NSMenu()
        menu.addItem(withTitle:"HoldSpeak Settings…",action:#selector(showSettings),keyEquivalent:",").target = self
        menu.addItem(withTitle:"Enable Dictation…",action:#selector(enable),keyEquivalent:"").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle:"Quit HoldSpeak",action:#selector(quit),keyEquivalent:"q").target = self
        statusItem.menu = menu
        syncPermissions()
        if tap == nil { showSettings() }
        permissionTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            self?.syncPermissions()
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        permissionTimer?.invalidate()
        stopAudio(); task?.cancel()
        if let tap=tap { CFMachPortInvalidate(tap) }
        if let source=source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
        if let monitor=localMonitor { NSEvent.removeMonitor(monitor) }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    private func label(_ text:String, size:CGFloat=13, bold:Bool=false) -> NSTextField {
        let l=NSTextField(wrappingLabelWithString:text)
        l.font=bold ? .boldSystemFont(ofSize:size) : .systemFont(ofSize:size)
        l.textColor=bold ? .labelColor : .secondaryLabelColor
        return l
    }
    @objc func showSettings() {
        if let w=settingsWindow { w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); refresh(); return }
        let w=NSWindow(contentRect:NSRect(x:0,y:0,width:460,height:410),
            styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        w.title="HoldSpeak"; w.isReleasedWhenClosed=false; w.center()
        let root=NSStackView()
        root.orientation = .vertical; root.alignment = .leading; root.spacing=12
        root.edgeInsets=NSEdgeInsets(top:22,left:24,bottom:22,right:24)
        root.addArrangedSubview(label("HoldSpeak",size:26,bold:true))
        let intro=label("Hold your chosen key, speak, then release to type into the focused app.")
        intro.preferredMaxLayoutWidth=410; root.addArrangedSubview(intro)
        let kb=NSButton(title:"Hold key: "+keyName(code),target:self,action:#selector(captureKey))
        kb.bezelStyle = .rounded; keyButton=kb; root.addArrangedSubview(kb)
        let row=NSStackView(); row.orientation = .horizontal; row.spacing=10
        row.addArrangedSubview(label("Language"))
        let popup=NSPopUpButton(frame:.zero,pullsDown:false)
        let locales=SFSpeechRecognizer.supportedLocales().sorted {
            (Locale.current.localizedString(forIdentifier:$0.identifier) ?? $0.identifier) <
            (Locale.current.localizedString(forIdentifier:$1.identifier) ?? $1.identifier)
        }
        for locale in locales {
            popup.addItem(withTitle:Locale.current.localizedString(forIdentifier:locale.identifier) ?? locale.identifier)
            popup.lastItem?.representedObject=locale.identifier
        }
        if let item=popup.itemArray.first(where:{ ($0.representedObject as? String)==localeID }) {
            popup.select(item)
        } else if let item=popup.itemArray.first(where:{ ($0.representedObject as? String)=="en_US" }) {
            popup.select(item); localeID="en_US"
        }
        popup.target=self; popup.action=#selector(changeLanguage); languagePopup=popup
        row.addArrangedSubview(popup); root.addArrangedSubview(row)
        let b=NSButton(title:"Enable permissions",target:self,action:#selector(enable))
        b.bezelStyle = .rounded; enableButton=b; root.addArrangedSubview(b)
        let state=label(""); state.preferredMaxLayoutWidth=410; statusLabel=state
        root.addArrangedSubview(state)
        let holder=NSView(); holder.addSubview(root); root.translatesAutoresizingMaskIntoConstraints=false
        NSLayoutConstraint.activate([root.topAnchor.constraint(equalTo:holder.topAnchor),
            root.leadingAnchor.constraint(equalTo:holder.leadingAnchor),root.trailingAnchor.constraint(equalTo:holder.trailingAnchor)])
        w.contentView=holder; settingsWindow=w
        w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); refresh()
    }
    private func syncPermissions() {
        let trusted = AXIsProcessTrusted()
        let speech = SFSpeechRecognizer.authorizationStatus() == .authorized
        let mic = AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
        if trusted && speech && mic {
            if tap == nil { installTap() }
            else if let tap=tap, !CGEvent.tapIsEnabled(tap:tap) { CGEvent.tapEnable(tap:tap,enable:true) }
        } else if let existing=tap {
            if recording { finish() }
            CFMachPortInvalidate(existing)
            if let source=source { CFRunLoopRemoveSource(CFRunLoopGetMain(),source,.commonModes) }
            tap=nil; source=nil; keyDown=false
        }
        refresh()
    }
    private func refresh() {
        let trusted=AXIsProcessTrusted()
        let speech=SFSpeechRecognizer.authorizationStatus() == .authorized
        let mic=AVCaptureDevice.authorizationStatus(for:.audio) == .authorized
        let listening=tap.map { CGEvent.tapIsEnabled(tap:$0) } ?? false
        let supported=SFSpeechRecognizer(locale:Locale(identifier:localeID))?.supportsOnDeviceRecognition ?? false
        let ready=trusted && speech && mic && listening && supported
        let status = "Microphone: " + (mic ? "Granted" : "Missing") +
            "  ·  Speech: " + (speech ? "Granted" : "Missing") +
            "  ·  Accessibility: " + (trusted ? "Granted" : "Missing")
        let detail:String
        if ready { detail="Ready. Hold " + keyName(code) + " to dictate." }
        else if trusted && speech && mic && !supported { detail="Choose a language with on-device recognition." }
        else if tapFailed && trusted && speech && mic { detail="Keyboard listener unavailable. Quit and reopen HoldSpeak from Applications." }
        else { detail="Grant missing permissions, then return here. Status updates automatically." }
        let message=status + "\n" + detail
        if statusLabel?.stringValue != message { statusLabel?.stringValue=message }
        enableButton?.title=requestingPermissions ? "Requesting…" : "Enable / check permissions"
        enableButton?.isEnabled = !requestingPermissions
        keyButton?.title=capturing ? "Press a key to assign…" : "Hold key: "+keyName(code)
    }
    @objc private func changeLanguage() {
        if let id=languagePopup?.selectedItem?.representedObject as? String { localeID=id }
        refresh()
    }
    @objc private func captureKey() {
        if capturing { return }
        capturing=true; refresh()
        localMonitor=NSEvent.addLocalMonitorForEvents(matching:[.keyDown,.flagsChanged]) { [weak self] event in
            guard let self=self, self.capturing else { return event }
            let k=Int64(event.keyCode)
            if k == 53 { self.endCapture(); return nil }
            if k == 57 { return nil } // Caps Lock is a toggle, not a hold key.
            if let flag=modifierFlags[k], event.type == .flagsChanged {
                if let flags=event.cgEvent?.flags, !flags.intersection(flag).isEmpty { self.assign(k) }
            } else if event.type == .keyDown && !event.isARepeat { self.assign(k) }
            return nil
        }
    }
    private func assign(_ k:Int64) { code=k; endCapture(); show("Hold key set to "+keyName(k)) }
    private func endCapture() {
        capturing=false
        if let m=localMonitor { NSEvent.removeMonitor(m); localMonitor=nil }
        refresh()
    }
    @objc func enable() {
        guard !requestingPermissions else { return }
        requestingPermissions=true; refresh()
        SFSpeechRecognizer.requestAuthorization { [weak self] _ in
            AVCaptureDevice.requestAccess(for:.audio) { _ in
                DispatchQueue.main.async {
                    guard let self=self else { return }
                    self.requestingPermissions=false
                    if !AXIsProcessTrusted() {
                        let opts=[kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String:true] as CFDictionary
                        _ = AXIsProcessTrustedWithOptions(opts)
                    }
                    self.syncPermissions()
                    if AVCaptureDevice.authorizationStatus(for:.audio) == .denied {
                        self.show("Enable HoldSpeak in Microphone settings")
                    } else if SFSpeechRecognizer.authorizationStatus() == .denied {
                        self.show("Enable HoldSpeak in Speech Recognition settings")
                    }
                }
            }
        }
    }
    private func installTap() {
        if tap != nil { refresh(); return }
        let mask: CGEventMask=(1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue) | (1 << CGEventType.flagsChanged.rawValue)
        guard let t=CGEvent.tapCreate(tap:.cgSessionEventTap,place:.headInsertEventTap,options:.defaultTap,
            eventsOfInterest:mask,callback:tapCallback,userInfo:Unmanaged.passUnretained(self).toOpaque()) else {
            tapFailed=true
            return
        }
        tap=t; tapFailed=false
        let s=CFMachPortCreateRunLoopSource(kCFAllocatorDefault,t,0)
        source=s; CFRunLoopAddSource(CFRunLoopGetMain(),s,.commonModes); CGEvent.tapEnable(tap:t,enable:true)
        refresh()
    }
    fileprivate func handle(_ type:CGEventType,_ event:CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap=tap { CGEvent.tapEnable(tap:tap,enable:true) }
            keyDown=false
            if recording { finish() }
            return false
        }
        if capturing || event.getIntegerValueField(.eventSourceUserData) == 734219 { return false }
        let k=event.getIntegerValueField(.keyboardEventKeycode)
        guard k==code else { return false }
        if modifierFlags[k] == nil && !keyDown &&
            !event.flags.intersection([.maskCommand,.maskControl,.maskAlternate]).isEmpty { return false }
        let down:Bool
        if type == .flagsChanged, let flag=modifierFlags[k] { down = !event.flags.intersection(flag).isEmpty }
        else if type == .keyDown {
            if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 { return keyDown }
            down=true
        }
        else if type == .keyUp { down=false }
        else { return false }
        if !down && !keyDown { return false }
        if down && !keyDown { keyDown=true; start() }
        else if !down && keyDown { keyDown=false; if recording { finish() } }
        return true
    }
    private func focusedElement() -> AXUIElement? {
        let system=AXUIElementCreateSystemWide()
        var focused:CFTypeRef?
        guard AXUIElementCopyAttributeValue(system,kAXFocusedUIElementAttribute as CFString,&focused) == .success,
              let el=focused, CFGetTypeID(el)==AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(el,to:AXUIElement.self)
    }
    private func isSecureField() -> Bool {
        guard let focused=focusedElement() else { return false }
        var sub:CFTypeRef?
        AXUIElementCopyAttributeValue(focused,kAXSubroleAttribute as CFString,&sub)
        return (sub as? String)==(kAXSecureTextFieldSubrole as String)
    }
    private func start() {
        guard !recording && !finishing else { return }
        guard AXIsProcessTrusted(), SFSpeechRecognizer.authorizationStatus() == .authorized,
              AVCaptureDevice.authorizationStatus(for:.audio) == .authorized else { show("Enable permissions in HoldSpeak settings"); return }
        guard !isSecureField() else { show("Dictation is disabled in secure fields"); return }
        guard let r=SFSpeechRecognizer(locale:Locale(identifier:localeID)), r.supportsOnDeviceRecognition, r.isAvailable else {
            show("On-device speech unavailable for this language"); return
        }
        recognizer=r
        let e=AVAudioEngine(), req=SFSpeechAudioBufferRecognitionRequest()
        req.requiresOnDeviceRecognition=true; req.shouldReportPartialResults=true; req.taskHint = .dictation
        let input=e.inputNode, format=input.outputFormat(forBus:0)
        guard format.sampleRate > 0 && format.channelCount > 0 else { show("Microphone unavailable"); return }
        session=UUID(); let id=session
        bestText=""; targetPID=NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        targetElement=focusedElement()
        request=req; engine=e
        input.installTap(onBus:0,bufferSize:1024,format:format) { buffer,_ in req.append(buffer) }
        do { e.prepare(); try e.start() } catch {
            stopAudio(); req.endAudio(); request=nil; show("Could not start microphone"); return
        }
        recording=true; show("Listening…",persistent:true)
        task=r.recognitionTask(with:req) { [weak self] result,error in
            DispatchQueue.main.async {
                guard let self=self, self.session==id else { return }
                if let result=result { self.bestText=result.bestTranscription.formattedString }
                if result?.isFinal == true || error != nil {
                    if self.recording { self.keyDown=false }
                    self.complete(id)
                }
            }
        }
    }
    private func stopAudio() {
        if let e=engine { e.stop(); e.inputNode.removeTap(onBus:0) }
        engine=nil
    }
    private func finish() {
        recording=false; finishing=true
        stopAudio(); request?.endAudio()
        show("Finishing…",persistent:true)
        let id=session
        DispatchQueue.main.asyncAfter(deadline:.now()+2) { [weak self] in self?.complete(id) }
    }
    private func complete(_ id:UUID) {
        guard session==id && (recording || finishing) else { return }
        session=UUID(); recording=false; finishing=false
        stopAudio(); request?.endAudio(); request=nil; task?.cancel(); task=nil
        let text=bestText.trimmingCharacters(in:.whitespacesAndNewlines); bestText=""
        guard !text.isEmpty else { show("No speech detected"); return }
        let current=NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        let focusChanged = targetElement.map { original in focusedElement().map { !CFEqual(original,$0) } ?? true } ?? false
        targetElement=nil
        if current != targetPID || focusChanged || isSecureField() {
            if !isSecureField() { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text,forType:.string); show("Focus changed · copied to clipboard") }
            else { show("Focus changed · text not inserted") }
            return
        }
        paste(text)
    }
    private func paste(_ text:String) {
        let pb=NSPasteboard.general
        // Preserve clipboard items when possible, and never overwrite a later user copy.
        let saved: [NSPasteboardItem]=(pb.pasteboardItems ?? []).map { old in
            let item=NSPasteboardItem()
            for type in old.types { if let data=old.data(forType:type) { item.setData(data,forType:type) } }
            return item
        }
        pb.clearContents(); pb.setString(text,forType:.string)
        let count=pb.changeCount
        let down=CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:true)
        let up=CGEvent(keyboardEventSource:nil,virtualKey:CGKeyCode(kVK_ANSI_V),keyDown:false)
        down?.flags = .maskCommand; up?.flags = .maskCommand
        down?.setIntegerValueField(.eventSourceUserData,value:734219)
        up?.setIntegerValueField(.eventSourceUserData,value:734219)
        down?.post(tap:.cghidEventTap); up?.post(tap:.cghidEventTap)
        show("Text inserted")
        DispatchQueue.main.asyncAfter(deadline:.now()+1) {
            if pb.changeCount==count && !saved.isEmpty { pb.clearContents(); pb.writeObjects(saved) }
        }
    }
    private func show(_ text:String,persistent:Bool=false) {
        hideWork?.cancel()
        if panel==nil {
            let p=NSPanel(contentRect:NSRect(x:0,y:0,width:330,height:42),
                styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            p.level = .floating; p.isOpaque=false; p.backgroundColor=NSColor(calibratedWhite:0.12,alpha:0.95)
            p.hasShadow=true; p.ignoresMouseEvents=true; p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary]
            p.contentView?.wantsLayer=true; p.contentView?.layer?.cornerRadius=12
            let l=NSTextField(labelWithString:""); l.textColor = .white; l.alignment = .center
            l.frame=NSRect(x:8,y:11,width:314,height:21); l.lineBreakMode = .byTruncatingTail
            p.contentView?.addSubview(l); panel=p; panelLabel=l
        }
        panelLabel?.stringValue=text
        if let screen=NSScreen.main { panel?.setFrameOrigin(NSPoint(x:screen.visibleFrame.midX-165,y:screen.visibleFrame.minY+30)) }
        panel?.orderFrontRegardless()
        if !persistent {
            let work=DispatchWorkItem { [weak self] in self?.panel?.orderOut(nil) }
            hideWork=work; DispatchQueue.main.asyncAfter(deadline:.now()+2,execute:work)
        }
    }
}
let app=NSApplication.shared
let controller=Controller()
app.setActivationPolicy(.accessory)
app.delegate=controller
withExtendedLifetime(controller) { app.run() }
