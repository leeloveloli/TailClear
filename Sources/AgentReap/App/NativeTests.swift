import Foundation
import ProcessNative
enum NativeTests {
    static func run()->Int32 {
        let me=NativeProcesses.identity(getpid())
        guard me.alive,me.boot != "unavailable",ar_clock_ns()>0 else{return 1}
        guard Scanner.inside("/a/repo/src","/a/repo"),!Scanner.inside("/a/repo-api","/a/repo") else{return 1}
        guard ProcessTable([]).descendants(of:0).isEmpty,ProcessTable([]).descendants(of:1).isEmpty else{return 1}
        let own=NativeProcesses.snapshot().first{$0.pid==getpid()}
        guard var row = own, row.birth == me.birth else { return 1 }
        let lease = TaskLease(id: UUID().uuidString, token: String(repeating: "A", count: 64),
                              label: "selftest", cwd: "/", owner: me, child: me)
        guard let path = ProcessTable.exePath(me.pid) else { return 1 }
        let changed = ProcessGuard.refusalReason(
            pid: me.pid, expectedBirth: me.birth, expectedBoot: me.boot,
            expectedPath: "/other/" + PathName.lastComponent(path), isAuto: false, config: RulesConfig()
        )
        guard changed?.contains("切换映像") == true else { return 1 }
        row.tokenReadable = false
        guard !TaskCollector.scanComplete(lease, [row]) else { return 1 }
        print("native selftest OK");return 0
    }
    static func extended()->Int32 {
        guard ProcessInfo.processInfo.environment["AGENTREAP_DATA"] != nil else{return 2}
        let start=ProcessInfo.processInfo.systemUptime
        let result=Shell.run("/bin/sh",["-c","trap '' TERM; exec /bin/sleep 90"],timeout:0.4)
        let elapsed=ProcessInfo.processInfo.systemUptime-start
        NativeCLI.printJSON(["exit":Double(result.code),"elapsed":elapsed])
        return result.code==124 && elapsed<6 ? 0:1
    }
}
