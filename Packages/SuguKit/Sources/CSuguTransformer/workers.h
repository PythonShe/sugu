// A few threads that run one job together.
#pragma once

#include <pthread.h>

#include <atomic>
#include <condition_variable>
#include <functional>
#include <mutex>
#include <thread>
#include <vector>

/// Threads kept asleep between jobs. A job runs once on each of `count`
/// threads, the caller's among them, all at the same time: unlike
/// dispatch_apply, which may run its iterations one after another, so that
/// they could never wait for each other.
class Workers {
 public:
  explicit Workers(int count) : count_(count) {}

  ~Workers() {
    {
      std::lock_guard<std::mutex> lock(mutex_);
      stopping_ = true;
      generation_++;
    }
    wake_.notify_all();
    for (auto &thread : threads_) thread.join();
  }

  int count() const { return count_; }

  /// Calls `job(index)` on `parts` threads and returns when all are done.
  void run(int parts, const std::function<void(int)> &job) {
    if (parts <= 1) return job(0);
    if (threads_.empty())
      for (int i = 1; i < count_; i++) threads_.emplace_back([this, i] { loop(i); });
    {
      std::lock_guard<std::mutex> lock(mutex_);
      job_ = &job;
      parts_ = parts;
      pending_.store(parts - 1, std::memory_order_relaxed);
      generation_++;
    }
    wake_.notify_all();
    job(0);
    for (int spins = 0; pending_.load(std::memory_order_acquire) > 0; spins++) relax(spins);
  }

  /// Waits a little: other threads are about to finish their share.
  static void relax(int spins) {
    if (spins > 2000) {
      std::this_thread::yield();
      return;
    }
#if defined(__aarch64__)
    __asm__ __volatile__("yield");
#elif defined(__x86_64__)
    __asm__ __volatile__("pause");
#endif
  }

 private:
  void loop(int index) {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_setname_np("sugu.transformer");
    uint64_t seen = 0;
    while (true) {
      const std::function<void(int)> *job;
      {
        std::unique_lock<std::mutex> lock(mutex_);
        wake_.wait(lock, [&] { return generation_ != seen; });
        seen = generation_;
        if (stopping_) return;
        if (index >= parts_) continue;
        job = job_;
      }
      (*job)(index);
      pending_.fetch_sub(1, std::memory_order_release);
    }
  }

  const int count_;
  std::vector<std::thread> threads_;
  std::mutex mutex_;
  std::condition_variable wake_;
  const std::function<void(int)> *job_ = nullptr;
  int parts_ = 0;
  uint64_t generation_ = 0;
  bool stopping_ = false;
  std::atomic<int> pending_{0};
};

/// Where `parts` threads wait for each other, again and again.
class Barrier {
 public:
  explicit Barrier(int parts) : parts_(parts) {}

  void wait() {
    if (parts_ <= 1) return;
    const uint32_t round = round_.load(std::memory_order_relaxed);
    if (arrived_.fetch_add(1, std::memory_order_acq_rel) + 1 == parts_) {
      arrived_.store(0, std::memory_order_relaxed);
      round_.store(round + 1, std::memory_order_release);
      return;
    }
    for (int spins = 0; round_.load(std::memory_order_acquire) == round; spins++) Workers::relax(spins);
  }

 private:
  const int parts_;
  std::atomic<int> arrived_{0};
  std::atomic<uint32_t> round_{0};
};
