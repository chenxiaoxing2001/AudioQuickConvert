import SwiftUI
import FinderSync
import ServiceManagement

enum Appearance:String,CaseIterable {
    case system="跟随系统",light="浅色模式",dark="深色模式"
    var native:NSAppearance? {
        switch self {case .system:return nil;case .light:return NSAppearance(named:.aqua);case .dark:return NSAppearance(named:.darkAqua)}
    }
}

@MainActor final class Preferences:ObservableObject {
    static let shared=Preferences()
    private let service=SMAppService.loginItem(identifier:"local.cxx2001.AudioQuickConvert.Login")
    @Published var modelEnabled=UserDefaults.standard.bool(forKey:"modelEnabled"){
        didSet{UserDefaults.standard.set(modelEnabled,forKey:"modelEnabled")}
    }
    @Published var modelPath=UserDefaults.standard.string(forKey:"modelPath") ?? "" {
        didSet{UserDefaults.standard.set(modelPath,forKey:"modelPath")}
    }
    @Published var harmonyModelPath=SeparationPlan.initialHarmonyPath(.standard) {
        didSet{UserDefaults.standard.set(harmonyModelPath,forKey:"harmonyModelPath")}
    }
    @Published var modelGPU=SeparationPlan.gpuAvailable && (UserDefaults.standard.object(forKey:"modelGPU") as? Bool ?? true){
        didSet{UserDefaults.standard.set(modelGPU,forKey:"modelGPU")}
    }
    @Published var appearance=Appearance(rawValue:UserDefaults.standard.string(forKey:"appearance") ?? "") ?? .system {
        didSet{UserDefaults.standard.set(appearance.rawValue,forKey:"appearance")}
    }
    @Published var showMenuBarIcon=UserDefaults.standard.object(forKey:"showMenuBarIcon") as? Bool ?? true {
        didSet{UserDefaults.standard.set(showMenuBarIcon,forKey:"showMenuBarIcon")}
    }
    @Published private(set) var background=UserDefaults.standard.bool(forKey:"background") {
        didSet{UserDefaults.standard.set(background,forKey:"background")}
    }
    @Published private(set) var login=false
    @Published private(set) var approval=false
    @Published private(set) var finder=false
    @Published var failure=""
    func refresh(){
        let status=service.status
        let needsApproval=status == .requiresApproval
        let loginEnabled=status == .enabled || needsApproval
        let finderEnabled=FIFinderSyncController.isExtensionEnabled
        if approval != needsApproval {approval=needsApproval}
        if login != loginEnabled {login=loginEnabled}
        if finder != finderEnabled {finder=finderEnabled}
    }
    func setLogin(_ value:Bool){
        failure=""
        do {
            if value {
                if service.status != .enabled && service.status != .requiresApproval {try service.register()}
                background=true
            }else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
        }catch{failure="未能更改登录项。"+error.localizedDescription}
        refresh()
    }
    func setBackground(_ value:Bool){
        if !value {
            setLogin(false)
            guard !login else{return}
        }
        background=value
    }
}

// The transient slider value stays local until the gesture ends.
private struct BackgroundSlider:View {
    let name:String
    let value:Int
    let maximum:Int
    let suffix:String
    let commit:(Int)->Void
    @State private var draft:Double?
    @State private var editing=false
    var body:some View {
        let current=draft ?? Double(value)
        HStack(spacing:10){
            Text(name).frame(width:54,alignment:.leading)
            Slider(value:Binding(get:{current},set:{draft=$0}),in:0...Double(maximum),step:1) {active in
                editing=active
                if !active {finish()}
            }.accessibilityLabel(name)
            Text("\(Int(current.rounded()))"+suffix).monospacedDigit().foregroundStyle(.secondary)
                .frame(width:48,alignment:.trailing)
        }
        .onChange(of:draft){if !editing {finish()}}
    }
    private func finish(){
        guard let draft else{return}
        self.draft=nil
        let result=Int(draft.rounded())
        if value != result {commit(result)}
    }
}

private struct BackgroundControls:View {
    @ObservedObject private var wall=Wallpaper.shared
    var body:some View {
        VStack(spacing:10){
            HStack(spacing:8){
                Text("自定义背景").help("支持 JPG 和 PNG 静态图片")
                if wall.busy {ProgressView().controlSize(.small)}
                Spacer()
                if wall.enabled {
                    Button("更换图片…"){wall.choose()}.controlSize(.small).buttonBorderShape(.capsule).disabled(wall.busy)
                }
                Toggle("自定义背景",isOn:Binding(get:{wall.enabled},set:wall.setEnabled))
                    .labelsHidden().toggleStyle(.switch).disabled(wall.busy)
            }
            if wall.enabled {
                BackgroundSlider(name:"不透明度",value:wall.opacity,maximum:100,suffix:"%",commit:wall.setOpacity)
                BackgroundSlider(name:"高斯模糊",value:wall.pendingRadius ?? wall.radius,maximum:60,suffix:""){wall.load(radius:$0)}
                    .disabled(wall.busy)
            }
            if !wall.error.isEmpty {
                Text(wall.error).font(.callout).foregroundStyle(.orange).frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }
}

struct PreferencesView:View {
    @ObservedObject private var prefs=Preferences.shared
    let dismiss:()->Void
    let quitCompletely:()->Void
    private var appearanceCard:some View {
        VStack(alignment:.leading,spacing:13){
            Label("外观",systemImage:"circle.lefthalf.filled").font(.headline)
            Picker("外观",selection:$prefs.appearance){
                ForEach(Appearance.allCases,id:\.self){Text($0.rawValue).tag($0)}
            }.labelsHidden().pickerStyle(.segmented)
            Divider()
            BackgroundControls()
        }.padding(18).glass(22)
    }
    var converting=false
    @State private var modelError=""
    @AppStorage("gpuSeparationStatus") private var mpsStatus=""
    private func chooseModel(_ title:String,path:String,harmony:Bool){
        let panel=NSOpenPanel()
        panel.title="选择"+title
        panel.message=harmony ? "请选择精简版「和声分离模型」或原版 Karaoke 文件夹。":"请选择精简版「伴奏分离模型」或原版 Inst v2 文件夹。"
        panel.canChooseDirectories=true
        panel.canChooseFiles=false
        panel.allowsMultipleSelection=false
        panel.prompt="选择文件夹"
        let current=path.isEmpty ? (harmony ? prefs.modelPath:prefs.harmonyModelPath):path
        if !current.isEmpty {panel.directoryURL=URL(fileURLWithPath:current,isDirectory:true).deletingLastPathComponent()}
        guard panel.runModal() == .OK,let folder=panel.url else{return}
        do{
            if harmony {
                guard SeparationPlan.harmonyModel(in:folder) != nil else{
                    throw Problem("请选择精简版「和声分离模型」或原版 Karaoke 文件夹。")
                }
                prefs.harmonyModelPath=folder.path
            }else{
                let selected=try SeparationPlan.model(in:folder)
                mpsStatus=fm.isReadableFile(atPath:SeparationPlan.checkpoint(for:selected).path) ? "":"缺少同名 CKPT 文件，将使用 CPU。"
                prefs.modelPath=folder.path
            }
            modelError=""
        }catch{modelError=title+" · "+error.localizedDescription}
    }
    private func modelRow(_ title:String,path:String,harmony:Bool)->some View {
        HStack(spacing:12){
            VStack(alignment:.leading,spacing:3){
                Text(title).font(.body.weight(.medium))
                Text(path.isEmpty ? "尚未选择文件夹":path)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    .help(path)
            }.frame(maxWidth:.infinity,alignment:.leading)
            Button(path.isEmpty ? "选择…":"更改…"){chooseModel(title,path:path,harmony:harmony)}
                .buttonBorderShape(.capsule).fixedSize().accessibilityLabel("选择"+title+"文件夹")
        }
    }
    private var modelCard:some View {
        VStack(alignment:.leading,spacing:11){
            Toggle(isOn:$prefs.modelEnabled){
                Label("开启外挂分离模型",systemImage:"waveform.badge.plus").font(.headline).frame(maxWidth:.infinity,alignment:.leading)
            }.toggleStyle(.switch)
            if prefs.modelEnabled {
                Divider()
                modelRow("伴奏分离模型",path:prefs.modelPath,harmony:false)
                modelRow("和声分离模型",path:prefs.harmonyModelPath,harmony:true)
                if !modelError.isEmpty {Text(modelError).foregroundStyle(.orange).font(.caption)}
                Picker("计算设备",selection:$prefs.modelGPU){
                    Text("CPU").tag(false)
                    Text("GPU 加速").tag(true).disabled(!SeparationPlan.gpuAvailable)
                }.pickerStyle(.segmented)
                Label(SeparationPlan.gpuName ?? "未检测到可用的 GPU",systemImage:"cpu")
                    .frame(maxWidth:.infinity,alignment:.trailing)
                    .font(.callout.weight(.medium))
                Text(prefs.modelGPU ? (mpsStatus.isEmpty ? "支持原版和精简版模型，首次分离时验证 GPU。":mpsStatus):"CPU 支持原版和精简版模型")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(converting).padding(18).glass(22)
    }
    private var featureCard:some View {
        VStack(alignment:.leading,spacing:11){
            Label("辅助功能",systemImage:"slider.horizontal.3").font(.headline)
            HStack {
                Text("访达右键「转换为mp3」")
                Spacer()
                Text(prefs.finder ? "已启用":"未启用").font(.caption).foregroundStyle(.secondary)
                Button("管理扩展…"){FIFinderSyncController.showExtensionManagementInterface()}
                    .buttonBorderShape(.capsule).controlSize(.small)
            }
            Text("在访达扩展中启用「音频快捷转换」。MP3 保存在源文件旁，保留源文件。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            Toggle("显示菜单栏图标",isOn:$prefs.showMenuBarIcon)
            Divider()
            Toggle("后台运行",isOn:Binding(get:{prefs.background},set:prefs.setBackground))
            Text("后台运行时，关闭窗口会隐藏程序坞图标，菜单栏图标按上方设置显示。关闭后台运行会同时关闭登录自启。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider()
            Toggle("登录时自动启动后台",isOn:Binding(get:{prefs.login},set:prefs.setLogin))
            if prefs.approval {
                Button("在系统设置中允许登录项…"){SMAppService.openSystemSettingsLoginItems()}
            }
            if !prefs.failure.isEmpty {Text(prefs.failure).foregroundStyle(.orange).font(.callout).fixedSize(horizontal:false,vertical:true)}
        }.toggleStyle(.switch).padding(18).glass(22)
    }
    var body:some View {
        VStack(spacing:0){
            HStack{
                Text("设置").font(.title2.weight(.semibold))
                if let version=Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String {
                    Text("版本 "+version).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer()
                Button{dismiss()}label:{
                    Text("完成").font(.callout.weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal,17).frame(height:30)
                        .background(accent.gradient,in:Capsule()).contentShape(Capsule())
                }.buttonStyle(.plain).keyboardShortcut(.defaultAction)
            }.padding(.horizontal,26).padding(.top,20)
            ScrollView{
                VStack(spacing:14){
                    appearanceCard
                    modelCard
                    featureCard
                    Button(action:quitCompletely){
                        Label("完全退出",systemImage:"power")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth:.infinity,minHeight:38)
                            .background(Color(red:0.74,green:0.07,blue:0.12).opacity(0.8),in:Capsule())
                            .contentShape(Capsule())
                    }.buttonStyle(.plain)
                        .help("停止播放、转换和分离任务，退出前台和后台")
                }.padding(.horizontal,20).padding(.top,16).padding(.bottom,20)
            }.scrollBounceBehavior(.basedOnSize)
            .scrollIndicators(.never,axes:.vertical)
        }.frame(width:504,height:566)
        .background{AppBackdrop()}
        .tint(accent)
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)){_ in prefs.refresh()}
        .onExitCommand(perform:dismiss)
    }
}
