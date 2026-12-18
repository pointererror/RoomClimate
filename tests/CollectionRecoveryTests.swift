import Foundation
import ServiceManagement

@main
struct CollectionRecoveryTests {
    static func main() {
        typealias Recovery = CollectionRecovery
        var slow = Recovery(now:0)
        precondition(slow.next(now:0,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(slow.next(now:2,status:.enabled,occupied:false,reported:true) == .wait)
        precondition(slow.next(now:12,status:.enabled,occupied:true,reported:false) == .wait)
        precondition(slow.next(now:17,status:.enabled,occupied:true,reported:true) == .running)

        // 模拟系统已注册但旧签名令服务无法启动，重注册后才拿到进程锁。
        var stale = Recovery(now:0)
        precondition(stale.next(now:17,status:.enabled,occupied:false,reported:false) == .wait)
        precondition(stale.next(now:18,status:.enabled,occupied:false,reported:false) == .unregister)
        precondition(stale.next(now:20,status:.notRegistered,occupied:false,reported:false) == .wait)
        precondition(stale.next(now:24,status:.notRegistered,occupied:false,reported:false) == .register)
        precondition(stale.next(now:26,status:.enabled,occupied:true,reported:true) == .running)

        var blocked = Recovery(now:0)
        precondition(blocked.next(now:0,status:.requiresApproval,occupied:false,reported:false) == .approval)
        precondition(blocked.next(now:0,status:.notFound,occupied:false,reported:false) == .failed)
        precondition(blocked.next(now:18,status:.enabled,occupied:true,reported:false) == .failed)

        var stuck = Recovery(now:0)
        for t in [18.0,42.0] {
            precondition(stuck.next(now:t,status:.enabled,occupied:false,reported:false) == .unregister)
        }
        precondition(stuck.next(now:66,status:.enabled,occupied:false,reported:false) == .failed)

        var unavailable = Recovery(now:0)
        for t in [0.0,6.0,12.0] {
            precondition(unavailable.next(now:t,status:.notRegistered,occupied:false,reported:false) == .register)
        }
        precondition(unavailable.next(now:18,status:.notRegistered,occupied:false,reported:false) == .failed)
        print("Collection recovery: startup, stale registration, cooldown, approval and retry limits OK")
    }
}
