import SwiftUI
import AppKit

let accent=Color(red:0.13,green:0.48,blue:0.96)
let aqua=Color(red:0.08,green:0.75,blue:0.77)
private let wave=LinearGradient(colors:[aqua,accent],startPoint:.topLeading,endPoint:.bottomTrailing)

// Keep the standard titled, resizable window and let its background show
// through the title bar. Only the empty strip accepts window gestures.
private struct WindowTop: NSViewRepresentable {
    final class DragArea: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            guard let window, !window.styleMask.contains(.fullScreen) else { return }
            if event.clickCount == 2 {
                window.performZoom(nil)
            } else if event.clickCount == 1 {
                window.performDrag(with: event)
            }
        }
    }

    func makeNSView(context: Context) -> DragArea { DragArea() }
    func updateNSView(_ view: DragArea, context: Context) {}
}

extension View {
    func queueCapsule() -> some View {
        self.font(.callout.weight(.medium))
            .padding(.horizontal,14).frame(height:28)
            .background(Color.primary.opacity(0.065),in:Capsule())
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.14),lineWidth:1))
            .contentShape(Capsule())
    }
    @ViewBuilder func glass(_ radius:CGFloat)->some View {
        let shape=RoundedRectangle(cornerRadius:radius,style:.continuous)
        if #available(macOS 26.0,*) {
            self.glassEffect(.regular,in:shape)
        } else {
            self.background(.regularMaterial,in:shape)
                .overlay(shape.stroke(.white.opacity(0.25),lineWidth:0.8))
                .shadow(color:.black.opacity(0.055),radius:12,y:5)
        }
    }
}
struct Track:Identifiable {
    let id=UUID()
    let file:URL
    let audio:AudioInfo?
    let sourceStamp:SourceStamp?
    var output:URL?
    var error:String?
    var trashed=false
    var stems:URL?
    var warning:String?
}
struct PeakWave:View {
    let peaks:[Float]
    var body:some View {
        Canvas { context,size in
            guard !peaks.isEmpty,size.width>0 else{return}
            let n=max(1,Int(size.width/3))
            let dx=size.width/CGFloat(n)
            var path=Path()
            for i in 0..<n {
                let a=i*peaks.count/n
                let b=max(a+1,(i+1)*peaks.count/n)
                let level=CGFloat(peaks[a..<b].max() ?? 0)
                let h=max(1.2,size.height*sqrt(level))
                let rect=CGRect(x:CGFloat(i)*dx,y:(size.height-h)/2,width:dx*0.71,height:h)
                path.addRoundedRect(in:rect,cornerSize:CGSize(width:1,height:1))
            }
            context.fill(path,with:.linearGradient(Gradient(colors:[aqua,accent]),startPoint:.zero,endPoint:CGPoint(x:size.width,y:0)))
        }.frame(height:32).accessibilityLabel("源音频波形").help("全曲波形 · 各声道峰值")
    }
}
struct ListenButton:View {
    @ObservedObject var player:QueuePlayer
    let item:Track
    var selected:Bool {player.current==item.id}
    var file:URL? {item.trashed ? item.output:item.file}
    var action:String {
        if selected && player.loading{return "取消载入"}
        if selected && player.playing{return "暂停"}
        if selected{return "继续播放"}
        return item.trashed ? "播放转换结果":"播放源文件"
    }
    var body:some View {
        Button{if let file{player.toggle(item.id,file:file)}}label:{
            ZStack{
                Circle().fill(selected ? accent:accent.opacity(0.10))
                if selected && player.loading{
                    ProgressView().controlSize(.small).colorScheme(.dark)
                }else{
                    Image(systemName:selected && player.playing ? "pause.fill":"play.fill")
                        .font(.system(size:15,weight:.semibold))
                        .foregroundStyle(selected ? Color.white:accent)
                        .offset(x:selected && player.playing ? 0:1)
                }
            }.frame(width:38,height:38).contentShape(Circle())
        }.buttonStyle(.plain).disabled(item.audio==nil || file==nil)
            .opacity(item.audio==nil ? 0.35:1)
            .accessibilityLabel(action+" "+item.file.lastPathComponent).help(action)
    }
}

struct SeekWave:View {
    @ObservedObject var player:QueuePlayer
    let id:UUID
    let file:URL
    let peaks:[Float]
    let duration:Double?
    var selected:Bool {player.current==id && player.duration>0}
    var body:some View {
        VStack(spacing:3) {
            HStack(spacing:10) {
                GeometryReader { geo in
                    let width=geo.size.width
                    let fraction=selected ? min(1,max(0,player.position/player.duration)):0
                    let x=width*CGFloat(fraction)
                    ZStack(alignment:.leading){
                        PeakWave(peaks:peaks).opacity(selected ? 0.3:1)
                        if selected {
                            PeakWave(peaks:peaks).mask(alignment:.leading){Rectangle().frame(width:x)}
                            Capsule().fill(accent).frame(width:2,height:32).offset(x:x)
                        }
                    }.contentShape(Rectangle()).onTapGesture(coordinateSpace:.local){point in
                        if width>0 {player.seek(id,file:file,to:Double(point.x/width))}
                    }.help("点击波形，从这里试听")
                }.frame(height:32)
                if let total=duration ?? (selected ? player.duration:nil) {
                    Text(QueuePlayer.time(total))
                        .font(.callout).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        .accessibilityLabel("总时长 "+QueuePlayer.time(total))
                }
            }
            if selected {
                HStack(spacing:6){
                    Text(QueuePlayer.time(player.position))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button{player.stop()}label:{Label("停止",systemImage:"stop.fill")}
                        .buttonStyle(.plain).foregroundStyle(accent)
                }.font(.caption)
            }
        }
    }
}

struct Home:View {
    @State private var showingSettings=false
    @ObservedObject private var prefs=Preferences.shared
    @State private var player=QueuePlayer()
    @State private var tracks=[Track]()
    @State private var windowJobs=AudioJobs()
    @MainActor private func openSettings(){
        guard !showingSettings else{return}
        prefs.refresh()
        showingSettings=true
    }
    @MainActor private func releaseFiles(){
        showingSettings=false
        windowJobs.cancel()
        windowJobs=AudioJobs()
        player.stop()
        tracks.removeAll()
        active=nil;busy=false;scanning=false;stop=false
        splitProgress=nil;gpuFallback=false
        batchCount=0;done=0;alert="";hover=false
        deleteOriginal=false
        normalize()
    }
    @State private var target="mp3"
    @State private var quality=Quality()
    @State private var folder:URL?
    @State private var scanning=false
    @State private var separateAudio=false
    @State private var stemsMP3=false
    @State private var separateHarmony=false
    @AppStorage("mpsFast") private var mpsFast=true
    @AppStorage("rapidSeparation") private var rapidSeparation=false
    @State private var gpuFallback=false
    @State private var splitProgress:Double?
    @State private var deleteOriginal=false
    @State private var batchCount=0
    @State private var busy=false
    @State private var stop=false
    @State private var hover=false
    @State private var alert=""
    @State private var done=0
    @State private var batchFailures=0
    @State private var batchWarnings=0
    @State private var active:UUID?
    var locked:Bool {scanning || busy}
    var sources:[AudioInfo]{tracks.filter{!$0.trashed}.compactMap{$0.audio}}
    var profile:Profile{Profile(target,sources)}
    func automaticLabel(_ value:(Quality)->String)->String {
        let items=sources
        guard let first=items.first else{return "自动"}
        guard items.count==1 else{return "逐首最高"}
        return "自动 · "+value(Profile(target,[first]).resolved(quality,for:first))
    }
    var rates:[Int]{tracks.filter{!$0.trashed}.compactMap{$0.audio?.hz}}
    var ready:Int {rates.count}
    var hasMono:Bool {tracks.contains{!$0.trashed && $0.audio?.layout=="mono"}}
    var channelHint:String? {
        if quality.layout=="auto" {
            let layouts=profile.layouts
            let count=sources.filter{!layouts.contains($0.layout)}.count
            if count>0{return "有 \(count) 项源声道不受支持，将转为立体声"}
            return nil
        }
        if quality.layout=="mono"{return "立体声优先取左声道，全程静音时取右声道"}
        if quality.layout != "stereo"{return "单声道和立体声将合成为多声道"}
        return "输出左右双声道"
    }
    func normalize(){quality=profile.limit(quality,rates,hasMono)}
    func add(_ urls:[URL]){
        guard !locked else{return}
        let jobs=windowJobs
        scanning=true;done=0
        // A restored file may reuse the path of an earlier, recycled source.
        let existing=Set(tracks.filter{!$0.trashed}.map{$0.file.standardizedFileURL.path})
        Task {
            let candidates=await Task.detached(priority:.userInitiated){
                var seen=existing,result=[URL]()
                func insert(_ u:URL){
                    guard acceptsAudio(u),
                          (try? u.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile)==true,
                          seen.insert(u.standardizedFileURL.path).inserted else{return}
                    result.append(u)
                }
                for u in urls {
                    if jobs.cancelled {break}
                    if (try? u.resourceValues(forKeys:[.isDirectoryKey]).isDirectory)==true {
                        if let files=fm.enumerator(at:u,includingPropertiesForKeys:nil,options:[.skipsHiddenFiles,.skipsPackageDescendants]){
                            while !jobs.cancelled,let f=files.nextObject() as? URL{insert(f)}
                        }
                    }else{insert(u)}
                }
                return result
            }.value
            guard !jobs.cancelled else{return}
            let old=tracks.count
            for file in candidates {
                do{
                    let (info,stamp)=try await jobs.perform{
                        let before=SourceStamp(file)
                        let audio=try preview(file)
                        guard before==SourceStamp(file) else{
                            throw Problem("识别时源文件发生了变化，请移除后重新添加。")
                        }
                        return (audio,before)
                    }
                    guard !jobs.cancelled else{return}
                    tracks.append(Track(file:file,audio:info,sourceStamp:stamp))
                }catch{
                    guard !jobs.cancelled else{return}
                    tracks.append(Track(file:file,audio:nil,sourceStamp:nil,error:error.localizedDescription))
                }
            }
            if old==tracks.count{alert="未找到新的音频文件，请检查文件内容或是否已在队列中。"}
            normalize();scanning=false
        }
    }
    func choose(_ output:Bool=false){
        let p=NSOpenPanel()
        p.canChooseDirectories=true;p.canChooseFiles = !output;p.allowsMultipleSelection = !output
        p.prompt=output ? "选择目录":"添加"
        if p.runModal() == .OK {
            if output {folder=p.url}else{add(p.urls)}
        }
    }
    @MainActor func start() async {
        guard !locked,ready>0,profile.restriction==nil else{return}
        batchCount=ready
        gpuFallback=false
        let jobs=windowJobs
        let shouldTrash=deleteOriginal
        let plan:SeparationPlan?
        if prefs.modelEnabled && separateAudio {
            guard !prefs.modelPath.isEmpty else{openSettings();return}
            var harmonyDirectory:URL?
            if separateHarmony {
                guard !prefs.harmonyModelPath.isEmpty else{openSettings();return}
                let selected=URL(fileURLWithPath:prefs.harmonyModelPath,isDirectory:true)
                guard SeparationPlan.harmonyModel(in:selected) != nil else{
                    alert="找不到和声模型。请在设置中更改「和声分离模型」路径，或关闭「分离和声」。"
                    return
                }
                harmonyDirectory=selected
            }
            plan=SeparationPlan(folder:URL(fileURLWithPath:prefs.modelPath),mp3:stemsMP3,gpu:prefs.modelGPU,harmonyDirectory:harmonyDirectory)
        }else{plan=nil}
        busy=true;stop=false;done=0;batchFailures=0;batchWarnings=0
        for i in tracks.indices where tracks[i].audio != nil && !tracks[i].trashed {
            if stop {break}
            // Stopping a retry must preserve the previous results of unstarted rows.
            tracks[i].stems=nil;tracks[i].output=nil;tracks[i].error=nil;tracks[i].warning=nil
            splitProgress=nil
            gpuFallback=false
            let id=tracks[i].id
            active=id
            let file=tracks[i].file,stamp=tracks[i].sourceStamp,t=target,d=folder,q=quality
            do{
                let result=try await jobs.perform{
                    let split:((URL)throws->URL)?=plan.map{ settings in
                        { output in
                            try settings.split(file,beside:output,fallback:{
                                Task{@MainActor in
                                    guard active==id else{return}
                                    gpuFallback=true
                                    splitProgress=max(splitProgress ?? 0,0.04)
                                }
                            }){ value in
                                Task{@MainActor in
                                    guard active==id else{return}
                                    tracks[i].output=output
                                    if settings.harmony && value>=SeparationPlan.harmonyStart && (splitProgress ?? 0)<SeparationPlan.harmonyStart {
                                        gpuFallback=false
                                    }
                                    splitProgress=max(splitProgress ?? 0,value)
                                }
                            }
                        }
                    }
                    var result=try convertTrack(file,t,d,q,deleteOriginal:shouldTrash && stamp != nil,
                                                expectedSource:stamp,separate:split)
                    if shouldTrash && stamp==nil && result.warning==nil {
                        result.warning="识别时无法确认源文件身份，已保留源文件。"
                    }
                    return result
                }
                guard !jobs.cancelled,active==id else{return}
                tracks[i].stems=result.stems
                tracks[i].output=result.output
                if result.trashed && player.current==tracks[i].id {player.stop()}
                tracks[i].trashed=result.trashed
                tracks[i].warning=result.warning
                if result.warning != nil {batchWarnings+=1}
            }catch{
                guard !jobs.cancelled,active==id else{return}
                tracks[i].error=error.localizedDescription
                batchFailures+=1
            }
            done+=1
        }
        splitProgress=nil;active=nil;busy=false;normalize()
    }
    var empty:some View {
        VStack(spacing:12){
            HStack(spacing:5){
                ForEach(Array([14,32,51,25,67,45,21,39,15].enumerated()),id:\.offset){ pair in
                    Capsule().frame(width:6,height:CGFloat(pair.element))
                }
            }.foregroundStyle(wave).padding(.bottom,12).accessibilityHidden(true)
            Text(scanning ? "正在识别音频":"拖入音频或文件夹").font(.system(size:21,weight:.semibold))
            Text("自动识别音频格式并分析 BPM").foregroundStyle(.secondary)
            Button("选择文件…"){choose()}.controlSize(.large).buttonBorderShape(.capsule).padding(.top,10).disabled(locked)
        }
    }
    func row(_ item:Track)->some View{
        HStack(spacing:12){
            ListenButton(player:player,item:item)
            VStack(alignment:.leading,spacing:5){
                HStack(spacing:8){
                    Text(item.file.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle).help(item.file.path)
                    Spacer(minLength:0)
                    if let audio=item.audio {
                        if let bpm=audio.bpm {
                            let value=String(format:"%.2f",bpm)
                            Text(value+" BPM")
                                .font(.system(size:11,weight:.semibold,design:.rounded)).monospacedDigit()
                                .foregroundStyle(accent).padding(.horizontal,8).padding(.vertical,3)
                                .background(accent.opacity(0.1),in:Capsule()).fixedSize()
                                .help("根据实际音频估算 · 右键复制节拍速度")
                                .contextMenu{
                                    Button("复制 BPM 数值"){
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(value,forType:.string)
                                    }
                                }
                        }else{
                            Text("BPM 未识别").font(.caption).foregroundStyle(.secondary).fixedSize()
                                .help("音频太短或未检测到稳定节拍")
                        }
                    }
                }
                Text(item.audio?.detail ?? "无法识别").font(.caption).monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
                if let audio=item.audio {
                    SeekWave(player:player,id:item.id,file:item.trashed ? (item.output ?? item.file):item.file,peaks:audio.peaks,duration:audio.duration).padding(.top,4)
                }
            }
            Spacer(minLength:4)
            if let stems=item.stems {
                Button{NSWorkspace.shared.activateFileViewerSelecting([stems])}label:{Image(systemName:"folder.badge.plus")}.help("在访达中显示分离文件夹")
            }
            if let warning=item.warning {
                Button{alert=warning}label:{Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(.orange)}.help(warning)
            }else if item.trashed {
                Image(systemName:"trash").foregroundStyle(.secondary).help("源文件已移到废纸篓")
            }
            if let msg=item.error {
                Button("查看错误"){alert=msg}.foregroundStyle(.red)
            }else if let url=item.output{
                Button{NSWorkspace.shared.activateFileViewerSelecting([url])}label:{
                    Label(url.pathExtension.uppercased(),systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                }.help("在访达中显示")
            }else if active==item.id {ProgressView().controlSize(.small)}
            else {Text("→  "+target.uppercased()).font(.caption.weight(.medium)).foregroundStyle(.secondary)}
            if !locked {
                Button{if player.current==item.id{player.stop()};tracks.removeAll{$0.id==item.id};done=0;normalize()}label:{
                    Image(systemName:"xmark.circle.fill").foregroundStyle(.tertiary)
                }.help("移除")
            }
        }.buttonStyle(.plain).padding(.horizontal,16).padding(.vertical,13)
    }
    var addTile:some View {
        Button{choose()}label:{
            let shape=RoundedRectangle(cornerRadius:13,style:.continuous)
            Image(systemName:"plus")
                .font(.system(size:19,weight:.medium))
                .foregroundStyle(.secondary)
                .frame(maxWidth:.infinity,minHeight:56)
                .background(.primary.opacity(0.025),in:shape)
                .overlay(shape.strokeBorder(.secondary.opacity(0.32),style:StrokeStyle(lineWidth:1,dash:[5,4])))
                .contentShape(shape)
        }.buttonStyle(.plain).disabled(locked)
            .accessibilityLabel("添加音频或文件夹").help("添加音频或文件夹（⌘O）")
            .padding(.horizontal,12).padding(.bottom,12)
    }
    var queue:some View {
        VStack(spacing:16){
            HStack(spacing:10){
                Text("转换队列").font(.title2.weight(.semibold))
                Text("\(tracks.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary).padding(.horizontal,8).padding(.vertical,3).background(.primary.opacity(0.06),in:Capsule())
                Spacer()
                Button{openSettings()}label:{
                    Image(systemName:"gearshape").font(.system(size:16,weight:.medium))
                        .frame(width:26,height:26).contentShape(Circle())
                }.buttonStyle(.plain).foregroundStyle(.secondary)
                    .accessibilityLabel("设置").help("设置（⌘,）")
            }
            ZStack{
                let shape=RoundedRectangle(cornerRadius:22,style:.continuous)
                shape.fill(hover ? accent.opacity(0.09):Color.primary.opacity(0.018))
                shape.stroke(hover ? accent:Color.secondary.opacity(0.24),style:StrokeStyle(lineWidth:hover ? 2:1,dash:tracks.isEmpty ? [6,6]:[]))
                if tracks.isEmpty {empty}
                else {
                    ScrollView {
                        VStack(spacing:0){
                            LazyVStack(spacing:0){
                                ForEach(tracks){item in
                                    row(item)
                                    if item.id != tracks.last?.id{Divider().padding(.leading,66)}
                                }
                            }
                            addTile
                        }
                    }.clipShape(shape)
                }
            }.contentShape(Rectangle()).dropDestination(for:URL.self){urls,_ in
                guard !locked else{return false};add(urls);return true
            }isTargeted:{hover=$0}
            HStack {
                Toggle("转换后删除源文件",isOn:$deleteOriginal)
                    .toggleStyle(.switch).controlSize(.small).tint(accent)
                    .foregroundStyle(deleteOriginal ? Color.primary:Color.secondary)
                    .fixedSize().disabled(locked)
                    .help("仅在转换成功并校验后移到废纸篓。含视频或多音轨的源文件会保留。标签和封面可能丢失。")
                Spacer(minLength:8)
                if scanning {ProgressView().controlSize(.small);Text("正在识别…")}
                else if busy {
                    ProgressView(value:Double(done),total:Double(max(1,batchCount))).tint(accent)
                    Text("\(done) / \(batchCount)").monospacedDigit()
                    Button(stop ? "正在停止…":"完成当前文件后停止"){stop=true}.disabled(stop)
                }else if done>0 {
                    Text("完成 \(done-batchFailures-batchWarnings) · 需查看 \(batchWarnings) · 失败 \(batchFailures)")
                        .lineLimit(1).minimumScaleFactor(0.8)
                }
                if !tracks.isEmpty && !busy {
                    Button{
                        player.stop()
                        tracks.removeAll()
                        done=0
                        batchCount=0
                        normalize()
                    }label:{
                        Text("全部移除").foregroundStyle(Color.primary).queueCapsule()
                    }.buttonStyle(.plain)
                        .fixedSize().disabled(locked)
                        .help("仅移除队列中的项目，保留源文件和转换结果")
                }
            }.font(.callout).foregroundStyle(.secondary).frame(height:28)
        }.padding(.top,4).padding(.bottom,12)
    }
    private let optionRowHeight:CGFloat=36
    private let sectionSpacing:CGFloat=13
    func option<T:Hashable>(_ name:String,_ value:String,_ choices:[T],_ binding:Binding<T>,_ label:@escaping (T)->String)->some View {
        HStack {
            Text(name)
            Spacer()
            if choices.isEmpty {
                Text("不适用").foregroundStyle(.secondary)
                Image(systemName:"chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
            }else{
                Menu{
                    ForEach(choices,id:\.self){v in
                        Button{binding.wrappedValue=v;normalize()}label:{
                            if binding.wrappedValue==v {Label(label(v),systemImage:"checkmark")}else{Text(label(v))}
                        }
                    }
                }label:{
                    HStack(spacing:6){Text(value).monospacedDigit();Image(systemName:"chevron.up.chevron.down").font(.caption2)}
                        .foregroundStyle(accent).padding(.vertical,8).contentShape(Rectangle())
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }.frame(height:optionRowHeight).foregroundStyle(choices.isEmpty ? Color.secondary.opacity(0.55):Color.primary)
    }
    private var splitStatus:String {
        guard let value=splitProgress else{return "等待普通转换"}
        if value<0.04{return "准备源音频"}
        if separateHarmony && value<0.92 {
            let stage=value<SeparationPlan.harmonyStart ? "1/2 人声与伴奏":"2/2 主唱与和声"
            return stage+(gpuFallback ? " · 已转 CPU":"")
        }
        if gpuFallback && value<0.92{return "GPU 不可用，已转 CPU"}
        if value<0.08{return prefs.modelGPU ? "正在加载 GPU 模型":"正在加载模型"}
        if value>=0.92{return "正在保存分轨"}
        return prefs.modelGPU ? (value<=0.08 ? "正在验证 MPS":"MPS · GPU 分离"):"CPU 分离"
    }
    private var separationModes:some View {
        let gpu=prefs.modelGPU
        let optimized=gpu && mpsFast
        let gpuHint="请在设置中将计算设备切换为「GPU 加速」。"
        return VStack(spacing:5){
            Toggle(isOn:$separateHarmony){
                Text("分离和声").frame(maxWidth:.infinity,alignment:.leading)
            }
            .help("先分离人声与伴奏，再从人声中分离主唱与和声。保留全部四条分轨。")
            Toggle(isOn:Binding(get:{gpu && mpsFast},set:{ enabled in
                mpsFast=enabled
                if !enabled {rapidSeparation=false}
            })){
                Text("使用 GPU 优化").frame(maxWidth:.infinity,alignment:.leading)
            }
            .disabled(!gpu)
            .help(gpu ? "使用 Metal 加速模型计算，保持原有的频谱分析密度。":gpuHint)
            Toggle(isOn:Binding(get:{optimized && rapidSeparation},set:{rapidSeparation=$0})){
                Text("CPU + GPU 极速模式").frame(maxWidth:.infinity,alignment:.leading)
            }
            .disabled(!optimized)
            .help(!gpu ? gpuHint : !optimized ? "请先开启「使用 GPU 优化」。":"CPU 处理频谱和音频重建，GPU 运行模型。极速模式减少分析次数和片段重叠，可能增加人声或伴奏残留。")
        }.toggleStyle(.switch).controlSize(.small).font(.callout)
    }
    private var separationControls:some View {
        VStack(alignment:.leading,spacing:7){
            Toggle(isOn:$separateAudio){
                Text("分离音频").frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.switch).controlSize(.small).frame(height:optionRowHeight)
            if separateAudio {
                HStack(spacing:6){
                    ForEach([false,true],id:\.self){ mp3 in
                        Button{stemsMP3=mp3}label:{
                            Text(mp3 ? "MP3 · 320 kbps":"WAV")
                                .font(.system(size:12,weight:.semibold,design:.rounded))
                                .lineLimit(1).frame(maxWidth:.infinity,minHeight:29)
                                .foregroundStyle(stemsMP3==mp3 ? Color.white:Color.primary)
                                .background(stemsMP3==mp3 ? accent:Color.primary.opacity(0.065),in:Capsule())
                                .contentShape(Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(stemsMP3==mp3 ? .isSelected:[])
                    }
                }.accessibilityElement(children:.contain).accessibilityLabel("分离格式")
                if busy {
                    HStack {
                        Text(splitStatus)
                        Spacer()
                        Text((splitProgress ?? 0).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                    }.font(.caption).foregroundStyle(.secondary)
                    ProgressView(value:splitProgress ?? 0).tint(accent).accessibilityLabel("分离进度")
                }else{
                    separationModes
                    if prefs.modelPath.isEmpty || (separateHarmony && prefs.harmonyModelPath.isEmpty) {
                        Button("在设置中选择模型…"){openSettings()}.buttonStyle(.link)
                    }
                }
            }
        }
    }
    private var outputOptions:some View {
        VStack(alignment:.leading,spacing:sectionSpacing){
            Text("输出格式").font(.headline)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:7),count:3),spacing:7){
                ForEach(normal,id:\.self){f in
                    Button{target=f}label:{
                        Text(f.uppercased()).font(.system(size:12,weight:.semibold,design:.rounded))
                            .frame(maxWidth:.infinity,minHeight:34)
                            .foregroundColor(target==f ? .white:.primary)
                            .background(target==f ? accent:Color.primary.opacity(0.055),in:Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                }
            }
            Divider()
            VStack(spacing:0){
                option("声道",layoutName(quality.layout),["auto"]+profile.layouts,$quality.layout,layoutName)
                option("采样率",quality.hz==0 ? automaticLabel{frequency($0.hz)}:frequency(quality.hz),profile.rates.isEmpty ? []:[0]+profile.rates,$quality.hz,frequency)
                option("位深度",quality.choice == .automatic ? automaticLabel{$0.choice.label}:quality.choice.label,profile.choices,$quality.choice){$0.label}
                if profile.type=="ogg" {
                    option("音质","Q\(quality.vorbis)",Array(0...10),$quality.vorbis){"Q\($0)"}
                }else{
                    let options=profile.commonBitrates(quality,rates,hasMono)
                    let label=quality.kbps==0 ? automaticLabel{"\($0.kbps) kbps"}:"\(quality.kbps) kbps"
                    option("码率",label,profile.lossy && profile.restriction==nil ? [0]+options:[],$quality.kbps){$0==0 ? "自动":"\($0) kbps"}
                }
            }
            if let hint=profile.restriction ?? channelHint {
                Text(hint).fixedSize(horizontal:false,vertical:true).font(.caption).foregroundStyle(profile.restriction == nil ? Color.secondary:Color.orange)
            }
            Divider()
            HStack {
                Image(systemName:"folder").foregroundStyle(.secondary)
                Text(folder?.lastPathComponent ?? "与源文件相同").lineLimit(1).truncationMode(.middle).help(folder?.path ?? "与源文件相同")
                Spacer()
                Menu("更改"){
                    Button("选择文件夹…"){choose(true)}
                    Button("与源文件相同"){folder=nil}
                }.menuStyle(.borderlessButton).fixedSize()
            }.frame(height:optionRowHeight)
            if prefs.modelEnabled {
                Divider()
                separationControls
            }
        }.fixedSize(horizontal:false,vertical:true)
    }
    var settings:some View{
        VStack(alignment:.leading,spacing:sectionSpacing){
            ScrollView {
                outputOptions
            }.scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never,axes:.vertical)
            Button{Task{await start()}}label:{
                Text(busy ? "正在转换…":ready==0 && done>0 ? "转换完成":done>0 ? "重新转换":ready>1 ? "转换 \(ready) 个文件":"开始转换")
                    .font(.headline).frame(maxWidth:.infinity,minHeight:45).foregroundStyle(.white)
                    .background(accent.gradient,in:Capsule())
            }.buttonStyle(.plain).disabled(ready==0 || profile.restriction != nil).opacity(ready==0 || locked || profile.restriction != nil ? 0.46:1)
        }.disabled(locked).padding(22).frame(width:298).glass(26)
        .onChange(of:target){normalize()}
        .onChange(of:prefs.modelEnabled){if !prefs.modelEnabled{separateAudio=false}}
    }
    var body:some View {
        VStack(spacing:0) {
            WindowTop().frame(height:34).accessibilityHidden(true)
            HStack(spacing:24){queue;settings}
                .allowsHitTesting(!showingSettings)
                .accessibilityHidden(showingSettings)
                .padding(.leading,28).padding(.trailing,18).padding(.bottom,18).padding(.top,2)
        }
            .frame(minWidth:850,minHeight:666)
            .ignoresSafeArea(.container,edges:.top)
            .background {AppBackdrop()}
            // Keep settings in the main window so Dock Quit stays available
            // and both views inherit the same native window appearance.
            .overlay {
                if showingSettings {
                    ZStack {
                        Color.black.opacity(0.22).ignoresSafeArea()
                            .onTapGesture {showingSettings=false}
                        PreferencesView(dismiss:{showingSettings=false},quitCompletely:{
                            windowJobs.cancel()
                            player.stop()
                            (NSApp.delegate as? AudioApp)?.quitCompletely()
                        },converting:busy)
                            .clipShape(RoundedRectangle(cornerRadius:28,style:.continuous))
                            .overlay(RoundedRectangle(cornerRadius:28,style:.continuous)
                                .strokeBorder(.primary.opacity(0.12),lineWidth:1))
                            .shadow(color:.black.opacity(0.22),radius:24,y:10)
                            .contentShape(Rectangle())
                            .accessibilityAddTraits(.isModal)
                    }
                }
            }
            .tint(accent)
            .alert("音频快捷转换",isPresented:Binding(get:{!alert.isEmpty},set:{if !$0{alert=""}})){Button("知道了"){alert=""}}message:{Text(alert)}
            .onReceive(player.message){alert=$0}
            .onReceive(NotificationCenter.default.publisher(for:.audioPreferences)){_ in openSettings()}
            .onReceive(NotificationCenter.default.publisher(for:.audioAdd)){_ in if !locked && !showingSettings{choose()}}
            .onReceive(NotificationCenter.default.publisher(for:.audioWindowClosed)){_ in releaseFiles()}
            .onDisappear{player.stop()}
            .onReceive(NotificationCenter.default.publisher(for:NSApplication.willTerminateNotification)){_ in windowJobs.cancel();player.stop()}
    }
}
