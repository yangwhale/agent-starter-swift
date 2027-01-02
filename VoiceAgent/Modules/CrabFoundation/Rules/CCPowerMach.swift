#if os(iOS)
    // ⚠️ 这个文件**只能** import Darwin，而且必须 `@preconcurrency`：Swift 6 下读 C 全局变量 `mach_task_self_`
    // 报「not concurrency-safe」；`@preconcurrency` 只对本文件、且只在**没有别的非 preconcurrency 导入
    // （比如 Foundation）也带进同一个符号**时才压得住（docker 里用 Glibc 的 `stdout` 复现、验证过同样的规则）。
    // 所以 task_info 单拎出来放这儿，`CCPowerMeter` 调它。
    @preconcurrency import Darwin

    /// 本进程的唤醒计数（`task_info(TASK_POWER_INFO)`）。耗电对照测试打点用，见 `CCPowerMeter`。
    nonisolated enum CCPowerMach {
        /// (中断唤醒, 把 CPU 从空闲里叫醒的唤醒)，累计值；取不到 ⇒ nil。
        static func wakeups() -> (interrupt: UInt64, platformIdle: UInt64)? {
            var info = task_power_info()
            var count = mach_msg_type_number_t(MemoryLayout<task_power_info>.size / MemoryLayout<natural_t>.size)
            let task = mach_task_self_
            let kr = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(task, task_flavor_t(TASK_POWER_INFO), $0, &count)
                }
            }
            guard kr == KERN_SUCCESS else { return nil }
            return (info.task_interrupt_wakeups, info.task_platform_idle_wakeups)
        }
    }
#endif
