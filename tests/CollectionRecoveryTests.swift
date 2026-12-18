import Foundation
import ServiceManagement

@main
struct CollectionRecoveryTests {
    static func main() {
        typealias Recovery = CollectionRecovery
        var slow = Recovery(now:0)
        precondition(slow.next(now:0,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(slow.next(now:2,status:.enabled,occupied:false,reported:true) == .wait)
        precondition(slow.next(now:4,status:.enabled,occupied:true,reported:false) == .wait)
        precondition(slow.next(now:5,status:.enabled,occupied:true,reported:true) == .running)

        // 模拟系统已注册但旧签名令服务无法启动，重注册后才拿到进程锁。
        var stale = Recovery(now:0)
        precondition(stale.next(now:4.99,status:.enabled,occupied:false,reported:false) == .wait)
        precondition(stale.next(now:5,status:.enabled,occupied:false,reported:false) == .unregister)
        precondition(stale.next(now:6.99,status:.notRegistered,occupied:false,reported:false) == .wait)
        precondition(stale.next(now:7,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(stale.next(now:8,status:.enabled,occupied:true,reported:true) == .running)

        var retry = Recovery(now:0)
        precondition(retry.next(now:0,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(retry.next(now:1.99,status:.notRegistered,occupied:false,reported:false) == .wait)
        precondition(retry.next(now:2,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(retry.next(now:6.99,status:.enabled,occupied:false,reported:false) == .wait)
        precondition(retry.next(now:7,status:.enabled,occupied:false,reported:false) == .unregister)

        var blocked = Recovery(now:0)
        precondition(blocked.next(now:0,status:.requiresApproval,occupied:false,reported:false) == .approval)
        precondition(blocked.next(now:0,status:.notFound,occupied:false,reported:false) == .failed)
        precondition(blocked.next(now:5,status:.enabled,occupied:true,reported:false) == .failed)

        // 计时从重新注册开始。等待期间若服务已就绪，不必等满 15 秒。
        var delayed = Recovery(now:0)
        precondition(delayed.next(now:0,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(delayed.next(now:5,status:.enabled,occupied:false,reported:false) == .unregister)
        precondition(delayed.next(now:7,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(delayed.next(now:12,status:.enabled,occupied:false,reported:false) == .wait)
        var early = delayed
        precondition(early.next(now:13,status:.enabled,occupied:true,reported:true) == .running)
        precondition(delayed.next(now:21.99,status:.enabled,occupied:false,reported:false) == .wait)
        precondition(delayed.next(now:22,status:.enabled,occupied:false,reported:false) == .unregister)
        precondition(delayed.next(now:23.99,status:.notRegistered,occupied:false,reported:false) == .wait)
        precondition(delayed.next(now:24,status:.notRegistered,occupied:false,reported:false) == .register)
        var stuck = delayed
        precondition(delayed.next(now:25,status:.enabled,occupied:true,reported:true) == .running)
        precondition(stuck.next(now:29,status:.enabled,occupied:false,reported:false) == .failed)

        var unavailable = Recovery(now:0)
        for t in [0.0,2.0,4.0] {
            precondition(unavailable.next(now:t,status:.notRegistered,occupied:false,reported:false) == .register)
        }
        precondition(unavailable.next(now:6,status:.notRegistered,occupied:false,reported:false) == .failed)
        print("Collection recovery: startup, stale registration, cooldown, approval and retry limits OK")
    }
}
