import Foundation

// Run only from the release check. Use the same conversion and waveform
// code as the UI, and never read music or settings from the user.
func verifyEmbeddedEncoders() throws {
    let dir=fm.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
    try fm.createDirectory(at:dir,withIntermediateDirectories:false)
    defer{try? fm.removeItem(at:dir)}
    for name in ["ffmpeg","mac"] {
        guard let tool=Bundle.main.url(forResource:name,withExtension:nil),
              fm.isExecutableFile(atPath:tool.path) else{throw Problem("缺少内置编码器 "+name)}
    }
    let tone=dir.appendingPathComponent("测试音频 440Hz.wav")
    try run("ffmpeg",["-nostdin","-v","error","-f","lavfi","-i","sine=frequency=440:sample_rate=44100:duration=1","-ac","2","-c:a","pcm_s16le",tone.path])
    for type in normal {
        do {
            let result=try convert(tone,type,dir,Quality())
            try run("ffmpeg",["-nostdin","-v","error","-xerror","-abort_on","empty_output"]+allowed+["-i",result.path,"-map","0:a:0","-f","null","-"])
            let scan=try scanPCM(result,tempoSource:probe(result))
            guard let duration=scan.duration,abs(duration-1)<0.15 else{throw Problem("波形时长异常")}
            guard scan.signal,!scan.peaks.isEmpty else{throw Problem("解码后未检测到音频信号")}
            print("PASS",type.uppercased())
        }catch{throw Problem(type.uppercased()+" 测试失败。"+error.localizedDescription)}
    }
}
