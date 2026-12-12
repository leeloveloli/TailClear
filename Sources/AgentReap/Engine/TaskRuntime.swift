import Foundation
import Darwin
import ProcessNative

enum PathName {
    private static let slash: UInt8 = 0x2F

    static func lastComponent(_ path: String) -> String {
        let utf8 = path.utf8
        guard !utf8.isEmpty else { return "" }
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] != slash { break }
            end = prev
        }
        if end == utf8.startIndex { return "/" }
        var cursor = end
        while cursor > utf8.startIndex {
            let prev = utf8.index(before: cursor)
            if utf8[prev] == slash {
                return String(decoding: utf8[cursor..<end], as: UTF8.self)
            }
            cursor = prev
        }
        return String(decoding: utf8[utf8.startIndex..<end], as: UTF8.self)
    }

    static func parentDirectory(_ path: String) -> String {
        let utf8 = path.utf8
        guard !utf8.isEmpty else { return "" }
        var end = utf8.endIndex
        while end > utf8.startIndex {
            let prev = utf8.index(before: end)
            if utf8[prev] != slash { break }
            end = prev
        }
        if end == utf8.startIndex { return "/" }
        var cursor = end
        var foundSlash = false
        while cursor > utf8.startIndex {
            let prev = utf8.index(before: cursor)
            if utf8[prev] == slash {
                foundSlash = true
                cursor = prev
                break
            }
            cursor = prev
        }
        guard foundSlash else { return "" }
        while cursor > utf8.startIndex {
            let prev = utf8.index(before: cursor)
            if utf8[prev] != slash { break }
            cursor = prev
        }
        if cursor == utf8.startIndex { return "/" }
        return String(decoding: utf8[utf8.startIndex..<cursor], as: UTF8.self)
    }
}

struct ProcessIdentity: Codable, Hashable {
    var pid: Int32
    var birth: UInt64
    var boot: String
    var alive: Bool { birth != 0 && boot == NativeProcesses.boot && ar_birth(pid) == birth }
}
struct NativeProc {
    let pid: Int32, parent: Int32, group: Int32
    let birth: UInt64, cpu: UInt64, rss: UInt64
    let start: Double
    let path: String
    var token: String
    var tokenReadable = true
    var identity: ProcessIdentity { .init(pid: pid, birth: birth, boot: NativeProcesses.boot) }
}
enum NativeProcesses {
    static let boot: String = {
        var data = [CChar](repeating: 0, count: 128);var size = data.count
        guard sysctlbyname("kern.bootsessionuuid", &data, &size, nil, 0) == 0 else { return "unavailable" }
        return String(cString: data)
    }()
    static func identity(_ pid: Int32) -> ProcessIdentity { .init(pid: pid, birth: ar_birth(pid), boot: boot) }
    static func snapshotChecked(tokens: Bool = false, since:UInt64=0) -> [NativeProc]? {
        var pointer: UnsafeMutablePointer<ARProcess>?
        let count = ar_snapshot_after(&pointer, tokens ? 1 : 0, since)
        guard count >= 0, let pointer else { return nil }
        defer { ar_free(pointer) }
        return (0..<Int(count)).map { i in
            var p = pointer[i]
            let path = withUnsafePointer(to: &p.path) { $0.withMemoryRebound(to: CChar.self, capacity: 4096) { String(cString: $0) } }
            let token = withUnsafePointer(to: &p.token) { $0.withMemoryRebound(to: CChar.self, capacity: 65) { String(cString: $0) } }
            return NativeProc(pid:p.pid,parent:p.ppid,group:p.pgid,birth:p.birth,cpu:p.cpu_ns,rss:p.rss,start:p.start,path:path,token:token,tokenReadable:p.token_status >= 0)
        }
    }
    static func snapshot(tokens: Bool = false, since:UInt64=0) -> [NativeProc] {
        snapshotChecked(tokens: tokens, since: since) ?? []
    }
    static func token(_ pid: Int32) -> String {
        var buffer = [CChar](repeating:0,count:65)
        return ar_token(pid,&buffer,65) == 1 ? String(cString:buffer) : ""
    }
    static func tokenStatus(_ pid: Int32) -> (readable: Bool, value: String) {
        var buffer = [CChar](repeating: 0, count: 65)
        let rc = ar_token(pid, &buffer, 65)
        if rc == 1 { return (true, String(cString: buffer)) }
        if rc == 0 { return (true, "") }
        return (false, "")
    }
    static func command(_ pid: Int32) -> String {
        var buffer = [CChar](repeating:0,count:16384)
        return ar_command(pid,&buffer,Int32(buffer.count)) > 0 ? String(cString:buffer) : ""
    }
}

struct TaskLease: Codable, Identifiable {
    var schema = 1
    var id: String
    var token: String
    var label: String
    var cwd: String
    var owner: ProcessIdentity
    var child: ProcessIdentity
    var deadline: UInt64?
    var created = Date()
    var state = "running"
    var stopRequested = false
    var retained = false
    var retainedReason: String?
    var exitCode: Int32?
    var finished: Date?
    var members: [ProcessIdentity] = []
    var remaining: [Int32] = []
    var detail = ""
    var internalTask:Bool?
    var active: Bool { finished == nil }
}

enum TaskStore {
    static let root: String = ProcessInfo.processInfo.environment["AGENTREAP_DATA"] ??
        FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/AgentReap"
    static let tasks = root + "/tasks"
    static func prepare() throws {
        for dir in [root,tasks,root + "/locks"] {
            try FileManager.default.createDirectory(atPath:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            chmod(dir,0o700)
        }
    }
    static func validID(_ id: String) -> Bool { UUID(uuidString:id) != nil }
    static func lock<T>(_ name: String, nonblocking: Bool = false, shared: Bool = false, _ body: () throws -> T) throws -> T? {
        try prepare()
        let fd = open(root + "/locks/" + name + ".lock",O_CREAT|O_RDWR|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw error("Cannot open lock") }
        defer { close(fd) }
        while flock(fd, (shared ? LOCK_SH : LOCK_EX) | (nonblocking ? LOCK_NB : 0)) != 0 {
            if errno == EINTR { continue }
            if nonblocking && errno == EWOULDBLOCK { return nil }
            throw error("Cannot acquire task lock")
        }
        defer { flock(fd,LOCK_UN) }
        return try body()
    }
    static func error(_ text: String) -> NSError { NSError(domain:"AgentReap",code:1,userInfo:[NSLocalizedDescriptionKey:text]) }
    private struct FileStatKey: Equatable {
        let dev: dev_t
        let ino: UInt64
        let mode: mode_t
        let size: off_t
        let mtimeSec: Int
        let mtimeNsec: Int
        let ctimeSec: Int
        let ctimeNsec: Int
    }
    private struct CachedLease {
        let stat: FileStatKey
        let lease: TaskLease
    }
    private static let leaseCacheLock = NSLock()
    private static var leaseCacheByPath: [String: CachedLease] = [:]

    static func write<T:Encodable>(_ value:T,to path:String,durable:Bool=true) throws {
        let data = try JSONEncoder().encode(value)
        let tmp = path + "." + UUID().uuidString + ".tmp"
        let fd = open(tmp,O_WRONLY|O_CREAT|O_EXCL|O_CLOEXEC|O_NOFOLLOW,0o600)
        guard fd >= 0 else { throw error("Cannot create state") }
        var ok = true
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let n = Darwin.write(fd,bytes.baseAddress!.advanced(by:offset),bytes.count-offset)
                if n <= 0 { ok=false;break };offset += n
            }
        }
        if durable && fsync(fd) != 0 { ok=false }
        close(fd)
        guard ok, rename(tmp,path) == 0 else { unlink(tmp);throw error("State commit failed") }
        if durable {
            // Persist the directory entry before releasing a newly registered task.
            let directory = open(PathName.parentDirectory(path),O_RDONLY|O_CLOEXEC)
            if directory >= 0 { _ = fsync(directory); close(directory) }
        }
    }
    static func load(_ id:String) -> TaskLease? {
        var info = stat()
        guard validID(id), lstat(tasks+"/"+id+".json", &info) == 0,
              (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == getuid(),
              let data=try? Data(contentsOf:URL(fileURLWithPath:tasks+"/"+id+".json")),
              let lease=try? JSONDecoder().decode(TaskLease.self,from:data),lease.schema==1,lease.id==id,
              lease.owner.pid > 1, lease.child.pid > 1, lease.owner.birth != 0, lease.child.birth != 0,
              lease.owner.boot == lease.child.boot, lease.token.utf8.count == 64,
              lease.token.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else { return nil }
        return lease
    }
    static func inspectAll() -> (leases: [TaskLease], unreadable: Int) {
        guard let dir = opendir(tasks) else {
            return ([], errno == ENOENT ? 0 : 1)
        }
        defer { closedir(dir) }

        var jsonFiles: [String] = []
        while let entry = readdir(dir) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name.hasSuffix(".json") {
                jsonFiles.append(name)
            }
        }

        var livePaths = Set<String>()
        livePaths.reserveCapacity(jsonFiles.count)
        var leases: [TaskLease] = []
        leases.reserveCapacity(jsonFiles.count)
        var unreadable = 0
        var updates: [(String, CachedLease)] = []
        var removals: [String] = []

        leaseCacheLock.lock()
        let snapshotCache = leaseCacheByPath
        leaseCacheLock.unlock()

        for file in jsonFiles {
            let fullPath = tasks + "/" + file
            livePaths.insert(fullPath)
            var st = stat()
            guard lstat(fullPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
                unreadable += 1
                removals.append(fullPath)
                continue
            }
            let key = FileStatKey(
                dev: st.st_dev,
                ino: st.st_ino,
                mode: st.st_mode,
                size: st.st_size,
                mtimeSec: st.st_mtimespec.tv_sec,
                mtimeNsec: st.st_mtimespec.tv_nsec,
                ctimeSec: st.st_ctimespec.tv_sec,
                ctimeNsec: st.st_ctimespec.tv_nsec
            )
            if let cached = snapshotCache[fullPath], cached.stat == key {
                leases.append(cached.lease)
            } else {
                let id = String(file.dropLast(5))
                if let lease = load(id) {
                    updates.append((fullPath, CachedLease(stat: key, lease: lease)))
                    leases.append(lease)
                } else {
                    // Never cache unreadable/corrupt entries so fixed permissions or repaired files recover immediately.
                    removals.append(fullPath)
                    unreadable += 1
                }
            }
        }

        let dirPrefix = tasks + "/"
        leaseCacheLock.lock()
        for path in removals {
            leaseCacheByPath.removeValue(forKey: path)
        }
        for (path, entry) in updates {
            leaseCacheByPath[path] = entry
        }
        if leaseCacheByPath.count > livePaths.count {
            leaseCacheByPath = leaseCacheByPath.filter { path, _ in
                !path.hasPrefix(dirPrefix) || livePaths.contains(path)
            }
        }
        leaseCacheLock.unlock()

        leases.sort { $0.created > $1.created }
        return (leases, unreadable)
    }
    static func list() -> [TaskLease] {
        inspectAll().leases
    }
    static var unreadableCount:Int {
        inspectAll().unreadable
    }
    static func update(_ id:String,_ change:(inout TaskLease)->Void) throws {
        guard validID(id) else { throw error("Invalid task ID") }
        try lock(id) {
            guard var lease=load(id) else { throw error("Task record unavailable") }
            change(&lease);try write(lease,to:tasks+"/"+id+".json")
        }
    }
    static func create(_ lease:TaskLease) throws {
        try prepare();try lock(lease.id) {
            guard load(lease.id)==nil else { throw error("Task already registered") }
            try write(lease,to:tasks+"/"+lease.id+".json")
        }
    }
    static func requestStop(_ id: String) throws {
        try update(id) { task in
            guard task.active else { return }
            task.stopRequested = true
            task.retained = false
        }
    }
    static func markExpiredIfDue(_ id: String) throws -> Bool {
        guard validID(id) else { return false }
        let updated: Bool? = try lock("cleanup-" + id, nonblocking: true) {
            let committed: Bool? = try lock(id) {
                guard var lease = load(id) else { throw error("Task record unavailable") }
                guard lease.active,
                      lease.state == "running",
                      !lease.retained,
                      !lease.stopRequested,
                      let deadline = lease.deadline,
                      ar_clock_ns() >= deadline else { return false }
                lease.state = "stopping"
                lease.exitCode = 124
                lease.detail = "任务已超时，正在回收资源"
                try write(lease, to: tasks + "/" + id + ".json")
                return true
            }
            return committed ?? false
        }
        return updated ?? false
    }
    static func retain(_ id:String,reason:String) throws {
        guard !reason.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw error("A retention reason is required") }
        guard validID(id) else { throw error("Invalid task ID") }
        let changed:Bool? = try lock("cleanup-"+id,nonblocking:true) {
            try lock(id) {
                guard var task = load(id), task.active, task.state == "running", !task.stopRequested,
                      task.deadline.map({ ar_clock_ns() < $0 }) ?? true else {
                    throw error("任务已到期或开始回收，无法保留。")
                }
                task.retained = true
                task.retainedReason = String(reason.prefix(120))
                task.deadline = nil
                try write(task, to: tasks + "/" + id + ".json")
            }
            return true
        }
        if changed==nil {throw error("任务正在回收，请等待完成")}
    }
}

enum TaskCollector {
    /// Collect by inherited launch token, independent of ancestry or working directory.
    /// Tokens are accidental-leak containment, not a boundary against hostile same-user code.
    static func matching(_ lease:TaskLease,_ snapshot:[NativeProc]) -> [NativeProc] {
        guard lease.owner.boot==NativeProcesses.boot else { return [] }
        let byID=Dictionary(uniqueKeysWithValues:snapshot.map{($0.pid,$0)})
        var protected:Set<Int32>=[0,1,getpid(),lease.owner.pid],cur=getpid()
        var visited=Set<Int32>()
        while cur>1,visited.insert(cur).inserted,let p=byID[cur] {protected.insert(cur);cur=p.parent}
        // The saved members are diagnostic history. Never use them to override live ownership.
        return snapshot.filter { p in
            guard !protected.contains(p.pid), p.birth >= lease.child.birth else { return false }
            if !p.token.isEmpty { return p.token == lease.token }
            return p.identity == lease.child && p.parent == lease.owner.pid && lease.owner.alive
        }
    }
    static func scanComplete(_ lease: TaskLease, _ processes: [NativeProc]) -> Bool {
        guard lease.child.boot == NativeProcesses.boot else { return true }
        return !processes.contains { !$0.tokenReadable && $0.birth >= lease.child.birth && $0.identity.alive }
    }

    static func stop(_ id: String) throws -> Bool {
        try TaskStore.requestStop(id)
        if try cleanup(id) { return true }
        // The owner or the background service may already hold the cleanup lock.
        let until = ar_clock_ns() + 5_000_000_000
        while let task = TaskStore.load(id), task.active, task.state != "needsAttention", ar_clock_ns() < until {
            usleep(100_000)
        }
        return TaskStore.load(id)?.active == false
    }

    @discardableResult static func cleanup(_ id:String,grace:Double=1.5) throws -> Bool {
        guard TaskStore.validID(id) else { throw TaskStore.error("Invalid task ID") }
        let result:Bool? = try TaskStore.lock("cleanup-"+id,nonblocking:true) {
            guard let lease=TaskStore.load(id) else { return false }
            if !lease.active { return true }
            if lease.retained && !lease.stopRequested {
                // A retained server may outlive its launcher. Only retire the record after
                // repeated empty snapshots. This branch never signals a process.
                guard !lease.child.alive else { return false }
                for pass in 0..<3 {
                    guard let snapshot = NativeProcesses.snapshotChecked(tokens: true, since: lease.child.birth),
                          scanComplete(lease, snapshot), matching(lease, snapshot).isEmpty else { return false }
                    if pass < 2 { usleep(100_000) }
                }
                try TaskStore.update(id) {
                    $0.state = "finished"
                    $0.finished = Date()
                    $0.remaining = []
                    $0.retained = false
                    $0.detail = "已保留的任务及可识别的子进程已自行退出"
                }
                return true
            }
            return try collect(lease, grace: grace) { change in
                try TaskStore.update(id, change)
            }
        }
        return result ?? false
    }

    // A supervisor still owns the original launch identity when its record becomes unreadable.
    // Leave the damaged file untouched and use only that launch identity and live tokens.
    static func collect(_ lease: TaskLease, grace: Double = 1.5,
                        record: ((inout TaskLease) -> Void) throws -> Void) rethrows -> Bool {
        try record{$0.state="stopping";$0.detail="正在回收本任务资源"}
        let start=ar_clock_ns();var quiet=0;var observed=Set<ProcessIdentity>();var signalled=Set<ProcessIdentity>()
        // Re-scan through shutdown: TERM handlers can launch grandchildren after the first pass.
        repeat {
            let done: Bool? = try autoreleasepool {
                guard let snap = NativeProcesses.snapshotChecked(tokens:true,since:lease.child.birth) else {
                    // Snapshot/token scan failed: do not count this pass as a quiet cycle.
                    quiet = 0
                    return nil
                }
                let current=matching(lease,snap)
                if current.count>512 { try record{$0.state="needsAttention";$0.detail="超过单任务保护上限，停止自动处理"};return false }
                observed.formUnion(current.map(\.identity))
                // The kernel may still expose a dead child until its parent returns to waitpid.
                // The native snapshot excludes zombies and includes live, untagged children.
                let childPresent = snap.contains { $0.identity == lease.child }
                if current.isEmpty && !childPresent && scanComplete(lease, snap) { quiet += 1 } else { quiet=0 }
                if quiet>=3 {
                    try record{$0.state="finished";$0.finished=Date();$0.remaining=[];$0.detail="已确认可识别的临时进程均已退出"}
                    return true
                }
                let forced=Double(ar_clock_ns()-start)/1e9 >= grace
                for p in current where p.identity.alive {
                    if !forced && signalled.contains(p.identity) { continue }
                    // Birth is checked again immediately before every signal, never signal by name/group alone.
                    if p.identity.alive { _=kill(p.pid,forced ? SIGKILL:SIGTERM);signalled.insert(p.identity) }
                }
                return nil
            }
            if let done { return done }
            usleep(100_000)
        } while Double(ar_clock_ns()-start)/1e9 < grace+3
        let finalSnap = NativeProcesses.snapshotChecked(tokens:true,since:lease.child.birth)
        let remaining = finalSnap.map { matching(lease, $0).map(\.pid) } ?? Array(observed.map(\.pid))
        try record{$0.members=Array(observed);$0.remaining=remaining;$0.state="needsAttention";$0.detail="回收未完成，记录已保留，下次继续核对"}
        return false
    }
    static func sweep(activeTasks: [TaskLease]? = nil) -> Int {
        var finished=0
        let candidates = activeTasks ?? TaskStore.list().filter(\.active)
        for task in candidates {
            let expired=task.deadline.map{ar_clock_ns()>=$0} ?? false
            let childGone = !task.child.alive
            let ownerGone = !task.owner.alive
            if task.retained && !task.stopRequested && !childGone { continue }
            if expired || childGone || ownerGone || task.stopRequested || task.state=="stopping" {
                var shouldCleanup = childGone || ownerGone || task.stopRequested || task.state == "stopping"
                if expired {
                    if (try? TaskStore.markExpiredIfDue(task.id)) == true {
                        shouldCleanup = true
                    }
                }
                if shouldCleanup, (try? cleanup(task.id))==true { finished += 1 }
            }
        }
        return finished
    }
}
