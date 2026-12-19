import AppKit
import SwiftUI
import Combine
import os

@main @MainActor final class AudioApp:NSObject,NSApplicationDelegate,NSWindowDelegate {
    private var mainWindow:NSWindow?
    private let quick=QuickQueue()
    private var statusItem:NSStatusItem?
    private var iconPreference:AnyCancellable?
    private var appearance:AnyCancellable?
    private var inbox=QuickInbox.receiver
    private var openedFiles=false
    private var quitWhenIdle=false
    private var exiting=false
    private var readyToTerminate=false
    private var closing=false

    static func main(){
        if CommandLine.arguments.dropFirst().elementsEqual(["--verify-encoders"]) {
            do {try verifyEmbeddedEncoders()}
            catch {fputs(error.localizedDescription+"\n",stderr);exit(1)}
            return
        }
        let app=NSApplication.shared
        let delegate=AudioApp()
        app.delegate=delegate
        withExtendedLifetime(delegate){app.run()}
    }
    func applicationWillFinishLaunching(_ notification:Notification) {
        NSApp.setActivationPolicy(.accessory)
        quick.onIdle={ [weak self] in self?.exitIfIdle() }
        DistributedNotificationCenter.default().addObserver(self,selector:#selector(finderRequest(_:)),name:QuickInbox.signal,object:nil,suspensionBehavior:.deliverImmediately)
        buildMenus()
    }
    func applicationDidFinishLaunching(_ notification:Notification) {
        // Sandboxed Finder extensions cannot pass launch arguments.
        let normalLaunch=notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? true
        let args=CommandLine.arguments
        // A one-off Finder conversion should not flash an icon in the menu bar.
        if Preferences.shared.background {observeMenuBarIcon()}
        if args.contains("--background"){
            exitIfIdle()
        }else if !openedFiles && normalLaunch {
            showMain()
        }
    }
    func application(_ application:NSApplication,open urls:[URL]){
        for url in urls where url.scheme==QuickInbox.scheme && url.host=="mp3" {
            if let id=UUID(uuidString:url.lastPathComponent){receiveTicket(id)}
        }
        let files=urls.filter{$0.isFileURL}
        if !files.isEmpty {receiveFiles(files)}
    }
    @objc nonisolated private func finderRequest(_ note:Notification){
        guard let text=note.object as? String,let id=UUID(uuidString:text) else{return}
        Task{@MainActor in self.receiveTicket(id)}
    }
    private func receiveTicket(_ id:UUID){
        guard !exiting else{return}
        do {
            if let audio=try inbox.take(id){receiveFiles(audio)}
        } catch {
            Logger(subsystem:"local.cxx2001.AudioQuickConvert",category:"QuickMP3")
                .error("Ticket read failed: \(error.localizedDescription)")
        }
    }
    func application(_ sender:NSApplication,openFiles filenames:[String]){
        let accepted=receiveFiles(filenames.map{URL(fileURLWithPath:$0)})
        sender.reply(toOpenOrPrint:accepted ? .success:.failure)
    }
    @discardableResult private func receiveFiles(_ urls:[URL])->Bool {
        guard !exiting else{return false}
        openedFiles=true
        let audio=urls.compactMap(quickAudioURL)
        Logger(subsystem:"local.cxx2001.AudioQuickConvert",category:"QuickMP3")
            .notice("Received \(urls.count) items, accepted \(audio.count)")
        if audio.isEmpty {
            quick.showFailure("未收到支持的音频文件")
            return false
        }
        quick.enqueue(audio)
        return true
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool)->Bool{
        showMain()
        return false
    }
    private func observeMenuBarIcon(){
        guard iconPreference==nil else{return}
        iconPreference=Preferences.shared.$showMenuBarIcon.removeDuplicates().sink{[weak self] visible in
            self?.setMenuBarIcon(visible)
        }
    }
    private func setMenuBarIcon(_ visible:Bool){
        guard visible else{
            if let statusItem {NSStatusBar.system.removeStatusItem(statusItem)}
            statusItem=nil
            return
        }
        guard statusItem==nil else{return}
        let item=NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        let image=NSImage(systemSymbolName:"waveform",accessibilityDescription:"音频快捷转换")
        image?.isTemplate=true
        item.button?.image=image
        item.button?.toolTip="音频快捷转换"
        let menu=NSMenu()
        menu.addItem(withTitle:"打开音频快捷转换",action:#selector(showMain),keyEquivalent:"").target=self
        menu.addItem(withTitle:"设置…",action:#selector(settings),keyEquivalent:",").target=self
        menu.addItem(.separator())
        menu.addItem(withTitle:"退出音频快捷转换",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q").target=NSApp
        item.menu=menu
        statusItem=item
    }
    @objc private func showMain(){
        guard !exiting else{return}
        observeMenuBarIcon()
        closing=false
        NSApp.setActivationPolicy(.regular)
        if mainWindow==nil {
            let frame=NSRect(x:0,y:0,width:950,height:708)
            let win=NSWindow(contentRect:frame,styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
            win.title="音频快捷转换"
            win.titlebarAppearsTransparent=true
            win.titleVisibility = .hidden
            win.titlebarSeparatorStyle = .none
            win.collectionBehavior.insert(.fullScreenPrimary)
            win.isReleasedWhenClosed=false
            win.isRestorable=false
            win.delegate=self
            let host=NSHostingView(rootView:Home())
            host.sizingOptions=[.minSize]
            win.contentView=host
            win.minSize=NSSize(width:850,height:666)
            win.setFrame(frame,display:false)
            win.center()
            win.setFrameAutosaveName("AudioQuickMain")
            mainWindow=win
            appearance=Preferences.shared.$appearance.sink{[weak win] value in win?.appearance=value.native}
        }
        if mainWindow?.isMiniaturized==true{mainWindow?.deminiaturize(nil)}
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func windowWillClose(_ notification:Notification){
        closing=true
        NotificationCenter.default.post(name:.audioWindowClosed,object:nil)
        NSApp.setActivationPolicy(.accessory)
        DispatchQueue.main.async{[weak self] in self?.exitIfIdle()}
    }
    func quitCompletely(){
        guard !exiting else{return}
        exiting=true
        // Normal Quit also needs to stop window work before waiting for cleanup.
        NotificationCenter.default.post(name:.audioWindowClosed,object:nil)
        quick.cancelForExit()
        iconPreference=nil
        setMenuBarIcon(false)
        mainWindow?.orderOut(nil)
        // Let cancelled encoders unwind and remove their temporary output.
        DispatchQueue.global(qos:.userInitiated).async {
            _=AudioJobs.activeWork.wait(timeout:.now()+2)
            DispatchQueue.main.async {
                self.readyToTerminate=true
                if self.quitWhenIdle {NSApp.reply(toApplicationShouldTerminate:true)}
                else {NSApp.terminate(nil)}
            }
        }
    }
    private func exitIfIdle(){
        guard !exiting,!quick.running else{return}
        if quitWhenIdle {
            quitCompletely()
        }else if (closing || mainWindow==nil) && !Preferences.shared.background {
            NSApp.terminate(nil)
        }
    }
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply{
        if readyToTerminate {return .terminateNow}
        quitWhenIdle=true
        if !quick.running {quitCompletely()}
        return .terminateLater
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender:NSApplication)->Bool{false}
    @objc private func settings(){
        showMain()
        // Allow a newly created Home view to install its notification listener.
        DispatchQueue.main.async {
            NotificationCenter.default.post(name:.audioPreferences,object:nil)
        }
    }
    private func buildMenus(){
        let bar=NSMenu()
        func group(_ title:String)->NSMenu{
            let menu=NSMenu(title:title)
            let entry=bar.addItem(withTitle:title,action:nil,keyEquivalent:"")
            entry.submenu=menu
            return menu
        }
        let app=group("音频快捷转换")
        app.addItem(withTitle:"关于音频快捷转换",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(withTitle:"设置…",action:#selector(settings),keyEquivalent:",").target=self
        app.addItem(.separator())
        app.addItem(withTitle:"隐藏音频快捷转换",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"退出音频快捷转换",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file=group("文件")
        file.addItem(withTitle:"选择文件…",action:#selector(addFiles),keyEquivalent:"o").target=self
        file.addItem(withTitle:"关闭窗口",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit=group("编辑")
        for (title,action,key) in [("剪切","cut:","x"),("拷贝","copy:","c"),("粘贴","paste:","v"),("全选","selectAll:","a")]{
            edit.addItem(withTitle:title,action:Selector(action),keyEquivalent:key)
        }
        let windows=group("窗口")
        windows.addItem(withTitle:"最小化",action:#selector(NSWindow.performMiniaturize(_:)),keyEquivalent:"m")
        windows.addItem(withTitle:"缩放",action:#selector(NSWindow.performZoom(_:)),keyEquivalent:"")
        windows.addItem(withTitle:"进入全屏幕",action:#selector(NSWindow.toggleFullScreen(_:)),keyEquivalent:"f").keyEquivalentModifierMask=[.command,.control]
        NSApp.mainMenu=bar
        NSApp.windowsMenu=windows
    }
    @objc private func addFiles(){NotificationCenter.default.post(name:.audioAdd,object:nil)}
}
extension Notification.Name {
    static let audioAdd=Notification.Name("AudioQuickAddFiles")
    static let audioWindowClosed=Notification.Name("AudioQuickWindowClosed")
    static let audioPreferences=Notification.Name("AudioQuickPreferences")
}
