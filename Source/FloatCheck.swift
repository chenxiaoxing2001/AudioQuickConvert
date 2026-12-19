import Foundation
@main struct FloatCheck {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let seed=dir.appendingPathComponent("source.wav")
        try run("ffmpeg",["-v","error","-f","lavfi","-i","aevalsrc=1.5*sin(2*PI*440*t):s=384000:d=0.2","-c:a","pcm_f32le",seed.path])
        var q=Quality()
        q.choice = .float32
        for t in normal {
            let p=Profile(t)
            if !["wav","aiff"].contains(t) {
                precondition(!p.choices.contains(.float32) && p.limit(q,[]).choice == .automatic)
                continue
            }
            for hz in p.rates {
                q.hz=hz
                let out=try convert(seed,t,dir,q)
                let info=try identify(out)
                precondition(info.floating && info.bits==32 && info.hz==hz)
                print(info.detail)
                try fm.removeItem(at:out)
            }
            let auto=try convert(seed,t,dir,Quality())
            let round=try convert(auto,t=="wav" ? "aiff":"wav",dir,Quality())
            let result=try identify(round)
            precondition(result.floating)
            for file in [seed,round] {
                let raw=file.appendingPathExtension("raw")
                try run("ffmpeg",["-v","error","-i",file.path,"-f","f32le",raw.path])
            }
            let a=try Data(contentsOf:seed.appendingPathExtension("raw"))
            let b=try Data(contentsOf:round.appendingPathExtension("raw"))
            precondition(a==b && !a.isEmpty)
            try fm.removeItem(at:seed.appendingPathExtension("raw"))
            let integer=try convert(auto,t,dir,Quality(bits:32))
            let info=try identify(integer)
            precondition(!info.floating && info.bits==32)
            print("PASS",t,"float roundtrip",a.count,"bytes",info.detail)
        }
    }
}
