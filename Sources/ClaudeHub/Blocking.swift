import Foundation

/// 다른 프로그램을 실행하고 끝나기를 기다리는 일처럼 스레드를 붙잡는 작업을 전용 스레드에서 돌린다.
/// Task·DispatchQueue.global 의 스레드는 코어 수만큼뿐이라, 거기서 막고 기다리면 서로 기다리다 영원히 멈춘다.
/// 터미널 글자 입력(DispatchIO)도 같은 스레드를 쓰므로 함께 멈춘다
enum Blocking {
    /// 한 번에 돌리는 개수. 넘치면 차례를 기다린다
    private static let limit = 8
    private static let lock = NSLock()
    private static var waiting: [() -> Void] = []
    private static var active = 0

    /// alone: 차례를 기다리지 않고 따로 돌린다 (fetch·push 처럼 오래 걸려 자리를 차지하는 일)
    static func run<T>(alone: Bool = false, _ body: @escaping () -> T) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            let job = { c.resume(returning: autoreleasepool(invoking: body)) }
            if alone { thread(job) } else { enqueue(job) }
        }
    }

    /// 전용 스레드 하나에서 돌린다. 돌고 있는 작업이 결과를 기다리는 일(출력 읽기 등)은 차례를 기다리면 안 되므로 이것을 쓴다
    static func thread(_ body: @escaping () -> Void) {
        let t = Thread(block: body)
        t.qualityOfService = .userInitiated
        t.name = "claudehub-blocking"
        t.start()
    }

    private static func enqueue(_ job: @escaping () -> Void) {
        lock.lock()
        waiting.append(job)
        let start = active < limit
        if start { active += 1 }
        lock.unlock()
        if start { thread(work) }
    }

    /// 기다리는 작업이 없어질 때까지 차례로 돌린다
    private static func work() {
        while true {
            lock.lock()
            guard !waiting.isEmpty else {
                active -= 1
                lock.unlock()
                return
            }
            let job = waiting.removeFirst()
            lock.unlock()
            job()
        }
    }
}
