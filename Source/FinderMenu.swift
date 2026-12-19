import AppKit
import FinderSync
import os

@objc(AudioFinderMenu)
final class AudioFinderMenu: FIFinderSync {
    private let log=Logger(subsystem:"local.cxx2001.AudioQuickConvert",category:"Finder")
    // Only keep the latest menu selection, and only use it for the matching action.
    private var menuTag=0
    private var selection=[URL]()
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath:"/",isDirectory:true)]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard menuKind == .contextualMenuForItems,
              let urls=FIFinderSyncController.default().selectedItemURLs(),
              !urls.isEmpty, urls.allSatisfy(acceptsAudio) else{return nil}
        let menu=NSMenu()
        let item=menu.addItem(withTitle:"转换为mp3",action:#selector(convertSelection(_:)),keyEquivalent:"")
        item.target=self
        item.image=NSImage(systemSymbolName:"waveform",accessibilityDescription:nil)
        menuTag=menuTag==Int.max ? 1:menuTag+1
        selection=urls
        item.tag=menuTag
        return menu
    }

    // Finder can return a new menu item without the original representedObject.
    static func selectedAudio(_ sender:Any?,tag:Int,selection:[URL],current:()->[URL]?)->[URL] {
        guard tag>0,!selection.isEmpty else{return []}
        if let item=sender as? NSMenuItem,item.tag != 0 {
            // A previous menu's action must never target the new selection.
            guard item.tag==tag else{return []}
            return selection.compactMap(quickAudioURL)
        }
        // If Finder removed the tag, confirm the same files are still selected.
        guard let live=current(),live.count==selection.count else{return []}
        let audio=live.compactMap(quickAudioURL)
        guard audio.count==live.count,Set(audio.map(\.path))==Set(selection.map(\.path)) else{return []}
        return audio
    }
    private func report(_ message:String){
        log.error("Finder MP3: \(message,privacy:.private)")
        DispatchQueue.main.async {
            let alert=NSAlert()
            alert.messageText="无法开始 MP3 转换"
            alert.informativeText=message
            alert.window.level = .floating
            alert.runModal()
        }
    }
    @objc private func convertSelection(_ sender:Any?) {
        let urls=Self.selectedAudio(sender,tag:menuTag,selection:selection){
            FIFinderSyncController.default().selectedItemURLs()
        }
        guard !urls.isEmpty else{
            report("未收到音频文件，请在访达中重新选中文件后再试。")
            return
        }
        selection.removeAll()
        do {
            let id=try QuickInbox.sender.submit(urls)
            deliver(id,attempt:0)
        } catch {report("无法保存转换任务 · "+error.localizedDescription)}
    }

    private func deliver(_ id:UUID,attempt:Int) {
        let path=QuickInbox.sender.file(id).path
        guard FileManager.default.fileExists(atPath:path) else{return}
        if attempt==5 {
            if unlink(path)==0 {
                report("主程序未确认接收任务。请用 ⌘Q 完全退出音频快捷转换，重新打开后再试。")
            }
            return
        }
        DistributedNotificationCenter.default().postNotificationName(QuickInbox.signal,object:id.uuidString,userInfo:nil,deliverImmediately:true)
        if attempt==1 {
            if !NSWorkspace.shared.open(QuickInbox.wake(id)) {
                log.error("Failed to open QuickMP3 URL")
                let host=Bundle(for:AudioFinderMenu.self).bundleURL.deletingLastPathComponent()
                    .deletingLastPathComponent().deletingLastPathComponent()
                let config=NSWorkspace.OpenConfiguration()
                config.activates=false
                NSWorkspace.shared.openApplication(at:host,configuration:config){ [self] _,error in
                    if let e=error as NSError?,unlink(path)==0 {
                        report("无法启动音频快捷转换（"+e.domain+" "+String(e.code)+"）")
                    }
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+[0.35,0.6,1.5,3,6][attempt]){ [self] in
            deliver(id,attempt:attempt+1)
        }
    }
}
