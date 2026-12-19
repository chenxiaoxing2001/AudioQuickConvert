import Foundation
@main struct ChannelTests {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        func create(_ name:String,_ signal:String)throws->URL{
            let url=dir.appendingPathComponent(name+".wav")
            try run("ffmpeg",["-v","error","-f","lavfi","-i","aevalsrc="+signal+":s=48000:d=1","-c:a","pcm_f32le",url.path])
            return url
        }
        let seed=try create("mono-source","0.4*sin(2*PI*440*t)")
        let stereo=try create("dual","0.3*sin(2*PI*110*t)|0.7*sin(2*PI*220*t)")
        for (i,s) in ["0","0.1*gte(t\\,0.9)","0.00000001","-0.5"].enumerated(){
            let u=try create("left"+String(i),s+"|0.5")
            let p=try preview(u)
            precondition(p.layout=="stereo" && p.peaks.max()==0.5)
            let out=try convert(u,"wav",dir,Quality(layout:"mono"))
            let a=try preview(out)
            let expected:[Float]=[0.5,0.1,0.00000001,0.5]
            precondition(a.layout=="mono" && a.peaks.max()==expected[i])
            if i==1 {precondition(a.peaks.first==0 && a.peaks.last==0.1)}
            let raw=out.appendingPathExtension("pcm")
            try run("ffmpeg",["-v","error","-i",out.path,"-f","f32le",raw.path])
            let d=try Data(contentsOf:raw)
            let samples=d.withUnsafeBytes{Array($0.bindMemory(to:Float.self))}
            precondition(samples.count==48000)
            for (j,x) in samples.enumerated(){
                let ref:Float = i==3 ? -0.5 : (i==1 && j<43200 ? 0:expected[i])
                precondition(ref==x)
            }
            print("mono OK",i,a.peaks.count);fflush(stdout)
        }
        for t in normal {
            let p=Profile(t)
            for layout in ["auto"]+p.layouts{
                do {
                    let file=try convert(layout=="auto" ? seed:stereo,t,dir,Quality(layout:layout))
                    let info=try preview(file)
                    guard info.layout==(layout=="auto" ? "mono":layout),info.peaks.max() ?? 0 > 0 else{throw invalid}
                    print("OK",t,layout,info.layout)
                    if layout=="5.1" {
                        let keep=try convert(file,"wav",dir,Quality())
                        let down=try convert(file,"mp3",dir,Quality())
                        let k=try identify(keep),d=try identify(down)
                        guard k.layout=="5.1",d.layout=="stereo" else{throw invalid}
                        print("auto OK",t)
                    }
                }catch{print("ERROR",t,layout,error)}
                fflush(stdout)
            }
        }
    }
}
