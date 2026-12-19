import SwiftUI
import AppKit

func quickMP3(_ source:URL,progress:@escaping EncodeProgress)throws->URL {
    guard acceptsAudio(source),
          (try source.resourceValues(forKeys:[.isRegularFileKey])).isRegularFile==true else{throw invalid}
    return try convert(source,"mp3",nil,Quality(),progress:progress)
}

private struct ProgressCapsule:View {
    @ObservedObject var job:QuickQueue
    var body:some View {
        HStack(spacing:14){
            Image(systemName:job.failed ? "exclamationmark.triangle.fill":"waveform")
                .font(.system(size:22,weight:.medium)).foregroundStyle(job.failed ? Color.orange:Color.accentColor)
            VStack(alignment:.leading,spacing:7){
                HStack{
                    Text(job.title).font(.system(size:13,weight:.medium)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:6)
                    if let value=job.fraction {
                        Text("\(Int(value*100))%").font(.caption.monospacedDigit())
                    }
                }
                if !job.failed {
                    if let value=job.fraction {ProgressView(value:value).progressViewStyle(.linear)}
                    else {ProgressView().progressViewStyle(.linear)}
                }
            }
        }.padding(.horizontal,24).frame(width:332,height:72)
            .background(.regularMaterial,in:Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.13),lineWidth:1))
    }
}

@MainActor final class QuickQueue:ObservableObject {
    @Published var title=""
    @Published var fraction:Double?
    @Published var failed=false
    private let jobs=AudioJobs()
    private var pending=[URL]()
    func cancelForExit(){
        jobs.cancel()
        pending.removeAll()
        token=UUID()
        onIdle=nil
        dismiss()
    }
    private var panel:NSPanel?
    private var token=UUID()
    private(set) var running=false
    var onIdle:(()->Void)?
    private func present(){
        let size=NSSize(width:332,height:72)
        let p=NSPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        p.level = .floating
        p.isOpaque=false
        p.backgroundColor = .clear
        p.hasShadow=true
        p.ignoresMouseEvents=true
        p.hidesOnDeactivate=false
        p.isReleasedWhenClosed=false
        p.collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle,.transient]
        p.contentView=NSHostingView(rootView:ProgressCapsule(job:self))
        if let screen=NSScreen.screens.first(where:{$0.frame.contains(NSEvent.mouseLocation)}) ?? NSScreen.main {
            p.setFrameOrigin(NSPoint(x:screen.frame.midX-size.width/2,y:screen.frame.midY-size.height/2))
        }
        panel=p
        p.orderFrontRegardless()
    }
    func showFailure(_ message:String){
        guard !running else{return}
        title=message;failed=true;fraction=nil
        if panel==nil {present()}
        let id=UUID()
        token=id
        Task{
            try? await Task.sleep(for:.seconds(3))
            if !running && token==id {dismiss()}
        }
    }
    private func dismiss(){
        panel?.orderOut(nil)
        panel?.contentView=nil
        panel=nil
        running=false
        onIdle?()
    }
    func enqueue(_ urls:[URL]){
        guard !jobs.cancelled else{return}
        pending.append(contentsOf:urls.filter(acceptsAudio))
        guard !running,!pending.isEmpty else{return}
        running=true
        title="准备转换为 MP3"
        failed=false;fraction=nil
        if panel==nil {present()}
        Task {await process()}
    }
    private func process() async {
        let activity=ProcessInfo.processInfo.beginActivity(options:.userInitiated,reason:"MP3 转换")
        defer{ProcessInfo.processInfo.endActivity(activity)}
        while !pending.isEmpty {
            let url=pending.removeFirst()
            failed=false;fraction=nil
            let id=UUID()
            token=id
            title="MP3 · "+url.lastPathComponent
            do {
                let report:EncodeProgress={ [weak self] value in
                    Task { @MainActor in
                        guard let self,self.token==id else{return}
                        self.fraction=value
                    }
                }
                _=try await jobs.perform{try quickMP3(url,progress:report)}
                guard !jobs.cancelled else{return}
                token=UUID()
                fraction=1
                if pending.isEmpty {
                    title="已转换为 MP3"
                    try? await Task.sleep(for:.milliseconds(650))
                }
            }catch{
                guard !jobs.cancelled else{return}
                token=UUID()
                failed=true;fraction=nil
                title="转换失败 · "+error.localizedDescription
                try? await Task.sleep(for:.seconds(3))
            }
        }
        dismiss()
    }
}
