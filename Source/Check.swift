import Foundation

@main struct Check {
    static func main() throws {
        let dir=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let sources=CommandLine.arguments.dropFirst(2).map{URL(fileURLWithPath:$0)}
        guard !sources.isEmpty else{throw invalid}
        var failures=0
        for file in sources {
            for target in normal {
                do {
                    let out=try convert(file,target,dir,Quality())
                    defer{try? fm.removeItem(at:out)}
                    try run("ffmpeg",["-v","error","-nostdin","-xerror","-abort_on","empty_output","-i",out.path,"-map","0:a:0","-f","null","-"])
                    print(file.lastPathComponent,target,"OK")
                }catch{
                    failures+=1
                    print(file.lastPathComponent,target,"ERROR",error)
                }
                fflush(stdout)
            }
        }
        if failures>0 {exit(1)}
    }
}
