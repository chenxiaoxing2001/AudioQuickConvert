import Foundation

// Only the random ticket travels over notifications or Launch Services.
struct QuickInbox {
    static let signal=Notification.Name("local.cxx2001.AudioQuickConvert.quickMP3")
    static let scheme="cxx2001-audioquickconvert"
    static func wake(_ id:UUID)->URL {
        URL(string:"\(scheme)://mp3/\(id.uuidString)")!
    }
    static let sender=QuickInbox(support:FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0])
    static let receiver=QuickInbox(support:FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Containers/local.cxx2001.AudioQuickConvert.Finder/Data/Library/Application Support",isDirectory:true))
    let support:URL
    private var folder:URL {support.appendingPathComponent("QuickMP3Inbox",isDirectory:true)}
    func file(_ id:UUID)->URL {folder.appendingPathComponent(id.uuidString+".json",isDirectory:false)}
    private let limit=4*1024*1024
    private struct SelectionTooLarge:LocalizedError {
        var errorDescription:String? {"所选文件的路径信息超过 4 MB，请分批转换。"}
    }
    func submit(_ urls:[URL]) throws -> UUID {
        let fm=FileManager.default
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        for url in (try? fm.contentsOfDirectory(at:folder,includingPropertiesForKeys:[.contentModificationDateKey])) ?? [] {
            if url.pathExtension=="json",UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil,
               let date=try? url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate,
               date.timeIntervalSinceNow < -120 { _=unlink(url.path) }
        }
        let id=UUID()
        let data=try JSONEncoder().encode(urls.map{$0.path})
        guard data.count<=limit else{throw SelectionTooLarge()}
        try data.write(to:file(id),options:.atomic)
        return id
    }
    func take(_ id:UUID)throws->[URL]? {
        let path=file(id).path
        let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{
            if errno==ENOENT {return nil}
            throw POSIXError(POSIXErrorCode(rawValue:errno) ?? .EIO)
        }
        let handle=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer{try? handle.close()}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==getuid(),info.st_mode & S_IFMT == S_IFREG,
              info.st_size<=limit,abs(Date().timeIntervalSince1970-Double(info.st_mtimespec.tv_sec))<90,
              let data=try handle.read(upToCount:limit+1),data.count<=limit else{return nil}
        let paths=try JSONDecoder().decode([String].self,from:data)
        guard !paths.isEmpty,paths.allSatisfy({$0.hasPrefix("/") && !$0.utf8.contains(0)}) else{return nil}
        let urls=paths.map{URL(fileURLWithPath:$0,isDirectory:false)}
        // Only one receiver can acknowledge and enqueue a ticket.
        guard urls.allSatisfy(acceptsAudio),unlink(path)==0 else{return nil}
        return urls
    }
}
