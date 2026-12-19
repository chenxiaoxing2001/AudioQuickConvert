import Foundation
import AVFoundation
import Combine
import CoreAudio

private final class DefaultOutput {
    private static var address:AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector:kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope:kAudioObjectPropertyScopeGlobal,
                                   mElement:kAudioObjectPropertyElementMain)
    }
    private static let system=AudioObjectID(kAudioObjectSystemObject)
    private let listener:AudioObjectPropertyListenerBlock

    init(changed:@escaping @Sendable ()->Void) {
        listener={_,_ in changed()}
        var property=Self.address
        AudioObjectAddPropertyListenerBlock(Self.system,&property,.main,listener)
    }
    deinit {
        var property=Self.address
        AudioObjectRemovePropertyListenerBlock(Self.system,&property,.main,listener)
    }
    static func uid()->String? {
        var property=address
        var device=AudioDeviceID(kAudioObjectUnknown)
        var size=UInt32(MemoryLayout.size(ofValue:device))
        guard AudioObjectGetPropertyData(system,&property,0,nil,&size,&device)==noErr,
              device != kAudioObjectUnknown else{return nil}
        property.mSelector=kAudioDevicePropertyDeviceUID
        var value:Unmanaged<CFString>?
        size=UInt32(MemoryLayout.size(ofValue:value))
        guard AudioObjectGetPropertyData(device,&property,0,nil,&size,&value)==noErr,
              let value else{return nil}
        return value.takeRetainedValue() as String
    }
}

// The preview owns only its private temporary directory, never the source file.
final class PreviewAsset {
    private let scratch=fm.temporaryDirectory.appendingPathComponent("AudioQuickPreview-"+UUID().uuidString,isDirectory:true)
    private(set) var audio:AVAudioPlayer?
    private(set) var rendered=false

    init(_ file:URL)throws {
        try Task.checkCancellation()
        let ext=file.pathExtension.lowercased()
        if ["mp3","wav","aif","aiff","m4a","aac","flac","caf"].contains(ext),
           let native=try? AVAudioPlayer(contentsOf:file),native.duration.isFinite,native.duration>0 {
            audio=native
            return
        }
        try fm.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        do {
            let (input,info)=try inspect(file,scratch)
            try Task.checkCancellation()
            let kind=info.kind.components(separatedBy:" · ").last ?? ""
            if ["flac","mp3","wav","aiff","aac","m4a"].contains(kind) {
                let named=scratch.appendingPathComponent("preview."+kind)
                try fm.createSymbolicLink(at:named,withDestinationURL:input)
                if let native=try? AVAudioPlayer(contentsOf:named),native.duration.isFinite,native.duration>0 {
                    audio=native
                    return
                }
            }
            let wave=scratch.appendingPathComponent("listen.wav")
            try run("ffmpeg",["-v","error","-xerror","-nostdin"]+info.inputOptions+["-i",input.path,"-map","0:a:0","-vn","-c:a","pcm_s16le","-ac","2","-ar","48000",wave.path])
            try Task.checkCancellation()
            let decoded=try AVAudioPlayer(contentsOf:wave)
            guard decoded.duration.isFinite,decoded.duration>0 else{throw invalid}
            audio=decoded;rendered=true
        }catch{
            try? fm.removeItem(at:scratch)
            throw error
        }
    }
    deinit {
        audio?.stop()
        audio=nil
        try? fm.removeItem(at:scratch)
    }
}

@MainActor final class QueuePlayer:NSObject,ObservableObject,AVAudioPlayerDelegate {
    @Published private(set) var current:UUID?
    @Published private(set) var playing=false
    @Published private(set) var loading=false
    @Published private(set) var position=0.0
    @Published private(set) var duration=0.0
    let message=PassthroughSubject<String,Never>()
    private var asset:PreviewAsset?
    private var previewJobs:AudioJobs?
    private var work:Task<PreviewAsset,Error>?
    private var clock:Task<Void,Never>?
    private var switchTask:Task<Void,Never>?
    private lazy var output=DefaultOutput { [weak self] in
        Task { @MainActor in self?.outputChanged() }
    }
    private func outputChanged(){
        // Paused tracks pick up the latest device on the next resume.
        guard playing,let player=audio else{return}
        if switchTask == nil {
            clock?.cancel();clock=nil
            player.pause()
            if player.currentTime>0 {position=player.currentTime}
        }
        switchTask?.cancel()
        switchTask=Task { [weak self] in
            // Bluetooth handoffs may report several intermediate devices.
            try? await Task.sleep(nanoseconds:180_000_000)
            guard !Task.isCancelled,let self,self.playing else{return}
            self.switchTask=nil
            self.resume()
        }
    }
    private var request=UUID()
    private var fraction=0.0
    private var audio:AVAudioPlayer? {asset?.audio}
    static func time(_ value:Double)->String {
        let sec=Int(max(0,value))
        if sec>=3600 {return String(format:"%d:%02d:%02d",sec/3600,sec/60%60,sec%60)}
        return String(format:"%d:%02d",sec/60,sec%60)
    }
    func stop(){
        switchTask?.cancel();switchTask=nil
        request=UUID()
        previewJobs?.cancel();previewJobs=nil
        work?.cancel();work=nil
        clock?.cancel();clock=nil
        audio?.delegate=nil;audio?.stop();asset=nil
        current=nil;loading=false;playing=false;position=0;duration=0;fraction=0
    }
    func toggle(_ id:UUID,file:URL){
        if current != id {open(id,file:file,at:0);return}
        if loading {stop();return}
        if playing {
            if switchTask == nil {audio?.pause();position=audio?.currentTime ?? position}
            switchTask?.cancel();switchTask=nil
            playing=false;clock?.cancel();clock=nil
        }else{resume()}
    }
    func seek(_ id:UUID,file:URL,to value:Double){
        let point=min(0.99999,max(0,value))
        if current != id {open(id,file:file,at:point);return}
        fraction=point;position=point*duration
        audio?.currentTime=position
    }
    private func open(_ id:UUID,file:URL,at point:Double){
        stop()
        current=id;loading=true;fraction=point
        let token=request
        let jobs=AudioJobs()
        previewJobs=jobs
        AudioJobs.activeWork.enter()
        let task=Task.detached(priority:.userInitiated){
            try AudioJobs.$current.withValue(jobs){try PreviewAsset(file)}
        }
        work=task
        Task { [weak self] in
            defer{AudioJobs.activeWork.leave()}
            do {
                let item=try await task.value
                guard let self,self.request==token,let player=item.audio else{return}
                self.work=nil;self.asset=item;player.delegate=self
                self.duration=player.duration;self.position=self.fraction*player.duration
                if self.position>0{player.currentTime=self.position}
                self.loading=false;self.resume()
            }catch{
                guard let self,self.request==token else{return}
                self.stop();self.message.send("无法播放这首音频。"+error.localizedDescription)
            }
        }
    }
    private func resume(){
        guard let player=audio else{return}
        _=output
        let device=DefaultOutput.uid()
        if player.currentDevice != device {player.currentDevice=device}
        player.currentTime=position
        guard player.play() else{
            playing=false
            message.send("无法开始播放，请检查系统声音输出后重试。");return
        }
        playing=true
        clock?.cancel()
        clock=Task{[weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:100_000_000)
                guard !Task.isCancelled,let self,let p=self.audio else{return}
                self.position=p.currentTime
            }
        }
    }
    nonisolated func audioPlayerDidFinishPlaying(_ player:AVAudioPlayer,successfully flag:Bool){
        Task{@MainActor [weak self] in
            guard let self,self.audio === player else{return}
            self.stop()
            if !flag{self.message.send("音频播放中断。")}
        }
    }
    nonisolated func audioPlayerDecodeErrorDidOccur(_ player:AVAudioPlayer,error:Error?){
        Task{@MainActor [weak self] in
            guard let self,self.audio === player else{return}
            self.stop();self.message.send("无法解码这首音频。")
        }
    }
}
