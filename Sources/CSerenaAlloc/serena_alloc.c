#if defined(__APPLE__) && !defined(__STDC_WANT_LIB_EXT1__)
#define __STDC_WANT_LIB_EXT1__ 1
#endif
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif

#include "include/cserenaalloc.h"

#include <stddef.h>
#include <string.h>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <mach/mach.h>
#include <malloc/malloc.h>
#include <pthread.h>
#if defined(TARGET_OS_OSX) && TARGET_OS_OSX
#include <stdatomic.h>
#endif
#elif defined(__linux__)
#include <errno.h>
#include <fcntl.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#if defined(__GLIBC__)
#include <malloc.h>
#endif
#elif defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#ifndef PSAPI_VERSION
#define PSAPI_VERSION 2
#endif
#include <psapi.h>
#endif

static volatile uint64_t g_serena_sink = 0;

void serena_black_box_u64(uint64_t value) {
  g_serena_sink = value;
}

#if defined(__linux__)
static bool serena_parse_statm_resident_pages(
    const char *buf,
    size_t len,
    uint64_t *out_pages) {
  size_t i = 0;
  while (i < len && (buf[i] == ' ' || buf[i] == '\t')) {
    i++;
  }
  size_t field1_start = i;
  while (i < len && buf[i] >= '0' && buf[i] <= '9') {
    i++;
  }
  if (i == field1_start) {
    return false;
  }
  size_t sep_start = i;
  while (i < len && (buf[i] == ' ' || buf[i] == '\t')) {
    i++;
  }
  if (i == sep_start) {
    return false;
  }
  size_t field2_start = i;
  uint64_t pages = 0;
  while (i < len && buf[i] >= '0' && buf[i] <= '9') {
    uint64_t digit = (uint64_t)(buf[i] - '0');
    if (pages > (UINT64_MAX - digit) / 10ull) {
      return false;
    }
    pages = pages * 10ull + digit;
    i++;
  }
  if (i == field2_start) {
    return false;
  }
  *out_pages = pages;
  return true;
}

static bool serena_parse_status_kb_field(
    const char *buf,
    size_t len,
    const char *key,
    size_t key_len,
    uint64_t *out_bytes) {
  size_t i = 0;
  while (i < len) {
    size_t line_start = i;
    while (i < len && buf[i] != '\n') {
      i++;
    }
    size_t line_end = i;
    if (i < len && buf[i] == '\n') {
      i++;
    }
    size_t line_len = line_end - line_start;
    if (line_len > key_len && memcmp(buf + line_start, key, key_len) == 0) {
      size_t p = line_start + key_len;
      while (p < line_end && (buf[p] == ' ' || buf[p] == '\t')) {
        p++;
      }
      size_t num_start = p;
      uint64_t kb = 0;
      while (p < line_end && buf[p] >= '0' && buf[p] <= '9') {
        uint64_t digit = (uint64_t)(buf[p] - '0');
        if (kb > (UINT64_MAX - digit) / 10ull) {
          *out_bytes = UINT64_MAX;
          return true;
        }
        kb = kb * 10ull + digit;
        p++;
      }
      if (p > num_start) {
        *out_bytes = (kb > UINT64_MAX / 1024ull) ? UINT64_MAX : (kb * 1024ull);
        return true;
      }
    }
  }
  return false;
}

static size_t serena_read_proc_self_status(char *buf, size_t cap) {
  if (buf == NULL || cap < 2) {
    return 0;
  }
  int flags = O_RDONLY;
#ifdef O_CLOEXEC
  flags |= O_CLOEXEC;
#endif
  int fd = open("/proc/self/status", flags);
  if (fd < 0) {
    return 0;
  }
  size_t total = 0;
  while (total < cap - 1) {
    ssize_t n = read(fd, buf + total, cap - 1 - total);
    if (n > 0) {
      total += (size_t)n;
    } else if (n == 0) {
      break;
    } else if (errno != EINTR) {
      break;
    }
  }
  close(fd);
  buf[total] = '\0';
  return total;
}
#endif

SerenaThreadCPUTime serena_read_thread_cpu_time(void) {
  SerenaThreadCPUTime time = { 0, 0 };
#if defined(__APPLE__)
  thread_basic_info_data_t info;
  mach_msg_type_number_t count = THREAD_BASIC_INFO_COUNT;
  // pthread owns this send right. Sampling must not create or deallocate a port.
  mach_port_t current = pthread_mach_thread_np(pthread_self());
  if (thread_info(current, THREAD_BASIC_INFO, (thread_info_t)&info, &count) == KERN_SUCCESS) {
    time.user_seconds = info.user_time.seconds + info.user_time.microseconds * 1e-6;
    time.system_seconds = info.system_time.seconds + info.system_time.microseconds * 1e-6;
  }
#elif defined(__linux__)
  // The thread clock gives only total CPU. Prefer the per-thread split when available.
  struct rusage usage;
  if (getrusage(RUSAGE_THREAD, &usage) == 0) {
    time.user_seconds = usage.ru_utime.tv_sec + usage.ru_utime.tv_usec * 1e-6;
    time.system_seconds = usage.ru_stime.tv_sec + usage.ru_stime.tv_usec * 1e-6;
  } else {
    struct timespec total;
    if (clock_gettime(CLOCK_THREAD_CPUTIME_ID, &total) == 0) {
      time.user_seconds = total.tv_sec + total.tv_nsec * 1e-9;
    }
  }
#elif defined(_WIN32)
  FILETIME creation, exit_time, kernel, user;
  if (GetThreadTimes(GetCurrentThread(), &creation, &exit_time, &kernel, &user)) {
    time.user_seconds = (((uint64_t)user.dwHighDateTime << 32) | user.dwLowDateTime) * 1e-7;
    time.system_seconds = (((uint64_t)kernel.dwHighDateTime << 32) | kernel.dwLowDateTime) * 1e-7;
  }
#endif
  return time;
}

#if defined(__wasm__)
static uint64_t serena_read_wasm_linear_memory_bytes(void) {
  uint64_t pages = (uint64_t)__builtin_wasm_memory_size(0);
  return (pages > UINT64_MAX / 65536ull) ? UINT64_MAX : (pages * 65536ull);
}
#endif

uint64_t serena_read_process_rss_bytes(void) {
#if defined(__APPLE__)
  struct mach_task_basic_info info;
  mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
  kern_return_t kr = task_info(
      mach_task_self(),
      MACH_TASK_BASIC_INFO,
      (task_info_t)&info,
      &count);
  if (kr == KERN_SUCCESS) {
    return (uint64_t)info.resident_size;
  }
  return 0;
#elif defined(__linux__)
  int flags = O_RDONLY;
#ifdef O_CLOEXEC
  flags |= O_CLOEXEC;
#endif
  int fd = open("/proc/self/statm", flags);
  if (fd >= 0) {
    char buf[128];
    ssize_t n = 0;
    do {
      n = read(fd, buf, sizeof(buf) - 1);
    } while (n < 0 && errno == EINTR);
    close(fd);
    if (n > 0) {
      uint64_t resident_pages = 0;
      if (serena_parse_statm_resident_pages(buf, (size_t)n, &resident_pages)) {
        long page_size = sysconf(_SC_PAGESIZE);
        if (page_size > 0) {
          uint64_t ps = (uint64_t)page_size;
          if (resident_pages > UINT64_MAX / ps) {
            return UINT64_MAX;
          }
          return resident_pages * ps;
        }
      }
    }
  }
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) == 0 && usage.ru_maxrss > 0) {
    uint64_t kb = (uint64_t)usage.ru_maxrss;
    if (kb > UINT64_MAX / 1024ull) {
      return UINT64_MAX;
    }
    return kb * 1024ull;
  }
  return 0;
#elif defined(_WIN32)
  PROCESS_MEMORY_COUNTERS pmc;
  pmc.cb = (DWORD)sizeof(pmc);
  if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, (DWORD)sizeof(pmc))) {
    return (uint64_t)pmc.WorkingSetSize;
  }
  return 0;
#elif defined(__wasm__)
  return serena_read_wasm_linear_memory_bytes();
#else
  return 0;
#endif
}

uint64_t serena_read_process_phys_footprint_bytes(void) {
#if defined(__APPLE__)
  task_vm_info_data_t vm_info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  kern_return_t kr = task_info(
      mach_task_self(),
      TASK_VM_INFO,
      (task_info_t)&vm_info,
      &count);
  if (kr == KERN_SUCCESS && vm_info.phys_footprint > 0) {
    return (uint64_t)vm_info.phys_footprint;
  }
  return serena_read_process_rss_bytes();
#elif defined(__linux__)
  char buf[8192];
  size_t n = serena_read_proc_self_status(buf, sizeof(buf));
  if (n > 0) {
    uint64_t bytes = 0;
    if (serena_parse_status_kb_field(buf, n, "VmRSS:", 6, &bytes) && bytes > 0) {
      return bytes;
    }
    if (serena_parse_status_kb_field(buf, n, "RssAnon:", 8, &bytes) && bytes > 0) {
      return bytes;
    }
  }
  return serena_read_process_rss_bytes();
#elif defined(_WIN32)
  PROCESS_MEMORY_COUNTERS_EX pmcex;
  pmcex.cb = (DWORD)sizeof(pmcex);
  if (GetProcessMemoryInfo(
          GetCurrentProcess(), (PROCESS_MEMORY_COUNTERS *)&pmcex, (DWORD)sizeof(pmcex))) {
    if (pmcex.PrivateUsage > 0) {
      return (uint64_t)pmcex.PrivateUsage;
    }
    return (uint64_t)pmcex.WorkingSetSize;
  }
  return serena_read_process_rss_bytes();
#elif defined(__wasm__)
  return serena_read_wasm_linear_memory_bytes();
#else
  return 0;
#endif
}

uint64_t serena_read_process_peak_footprint_bytes(void) {
#if defined(__APPLE__)
  task_vm_info_data_t vm_info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  kern_return_t kr = task_info(
      mach_task_self(),
      TASK_VM_INFO,
      (task_info_t)&vm_info,
      &count);
  if (kr == KERN_SUCCESS && vm_info.ledger_phys_footprint_peak > 0) {
    return (uint64_t)vm_info.ledger_phys_footprint_peak;
  }
  struct mach_task_basic_info basic_info;
  mach_msg_type_number_t basic_count = MACH_TASK_BASIC_INFO_COUNT;
  if (task_info(
          mach_task_self(),
          MACH_TASK_BASIC_INFO,
          (task_info_t)&basic_info,
          &basic_count) == KERN_SUCCESS
      && basic_info.resident_size_max > 0) {
    return (uint64_t)basic_info.resident_size_max;
  }
  return serena_read_process_phys_footprint_bytes();
#elif defined(__linux__)
  char buf[8192];
  size_t n = serena_read_proc_self_status(buf, sizeof(buf));
  if (n > 0) {
    uint64_t bytes = 0;
    if (serena_parse_status_kb_field(buf, n, "VmHWM:", 6, &bytes) && bytes > 0) {
      return bytes;
    }
  }
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) == 0 && usage.ru_maxrss > 0) {
    uint64_t kb = (uint64_t)usage.ru_maxrss;
    return (kb > UINT64_MAX / 1024ull) ? UINT64_MAX : (kb * 1024ull);
  }
  return serena_read_process_rss_bytes();
#elif defined(_WIN32)
  PROCESS_MEMORY_COUNTERS pmc;
  pmc.cb = (DWORD)sizeof(pmc);
  if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, (DWORD)sizeof(pmc))) {
    return (uint64_t)pmc.PeakWorkingSetSize;
  }
  return serena_read_process_phys_footprint_bytes();
#elif defined(__wasm__)
  return serena_read_wasm_linear_memory_bytes();
#else
  return 0;
#endif
}

#if !defined(_WIN32) && !defined(__linux__)
static void serena_volatile_zero_bytes(void *ptr, size_t len) {
  volatile unsigned char *p = (volatile unsigned char *)ptr;
  while (len-- > 0) {
    *p++ = 0;
  }
}
#endif

void serena_secure_zero_bytes(void *ptr, size_t len) {
  if (ptr == NULL || len == 0) {
    return;
  }
#if defined(_WIN32)
  SecureZeroMemory(ptr, len);
#elif defined(__APPLE__)
  if (memset_s(ptr, len, 0, len) != 0) {
    serena_volatile_zero_bytes(ptr, len);
  }
#elif defined(__linux__)
  explicit_bzero(ptr, len);
#else
  serena_volatile_zero_bytes(ptr, len);
#endif
}

SerenaHeapStats serena_read_heap_stats(void) {
  SerenaHeapStats out = { 0, 0, 0, false, false };
#if defined(__APPLE__)
  malloc_statistics_t stats;
  stats.blocks_in_use = 0;
  stats.size_in_use = 0;
  malloc_zone_statistics(NULL, &stats);
  out.blocks_in_use = (uint64_t)stats.blocks_in_use;
  out.bytes_in_use = (uint64_t)stats.size_in_use;
  out.has_block_counter = true;
  out.has_byte_counter = true;
#elif defined(__linux__) && defined(__GLIBC__) && \
    (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 33))
  struct mallinfo2 mi = mallinfo2();
  uint64_t arena_bytes = (uint64_t)mi.uordblks;
  uint64_t mmap_bytes = (uint64_t)mi.hblkhd;
  out.blocks_in_use = 0;
  out.bytes_in_use = (arena_bytes > UINT64_MAX - mmap_bytes)
      ? UINT64_MAX
      : (arena_bytes + mmap_bytes);
  out.has_block_counter = false;
  out.has_byte_counter = true;
#endif
  out.resident_bytes = serena_read_process_rss_bytes();
  return out;
}

#if defined(__APPLE__) && defined(TARGET_OS_OSX) && TARGET_OS_OSX
typedef void(serena_malloc_logger_t)(
    uint32_t type,
    uintptr_t arg1,
    uintptr_t arg2,
    uintptr_t arg3,
    uintptr_t result,
    uint32_t num_hot_frames_to_skip);

extern serena_malloc_logger_t *malloc_logger;

/* 0 = idle, 1 = active window, 2 = ending window */
static _Atomic int g_window_active = 0;
static _Atomic int g_logger_installed = 0;
static _Atomic(pthread_t) g_window_thread = NULL;
static _Atomic(serena_malloc_logger_t *) g_prev_logger = NULL;
static _Atomic uint64_t g_window_alloc_count = 0;
static _Atomic uint64_t g_window_alloc_bytes = 0;
static pthread_once_t g_reentry_key_once = PTHREAD_ONCE_INIT;
static pthread_key_t g_reentry_key;
static _Atomic int g_reentry_key_ready = 0;

static void serena_init_reentry_key(void) {
  if (pthread_key_create(&g_reentry_key, NULL) == 0) {
    atomic_store_explicit(&g_reentry_key_ready, 1, memory_order_release);
  }
}

static void serena_malloc_logger(
    uint32_t type,
    uintptr_t a1,
    uintptr_t a2,
    uintptr_t a3,
    uintptr_t res,
    uint32_t num_hot_frames_to_skip) {
  int has_key = atomic_load_explicit(&g_reentry_key_ready, memory_order_acquire);
  if (has_key != 0) {
    if (pthread_getspecific(g_reentry_key) != NULL) {
      return;
    }
    (void)pthread_setspecific(g_reentry_key, (const void *)(uintptr_t)1);
  }
  if (atomic_load_explicit(&g_window_active, memory_order_acquire) == 1) {
    pthread_t target = atomic_load_explicit(&g_window_thread, memory_order_acquire);
    if (target != NULL && pthread_equal(pthread_self(), target) != 0) {
      if ((type & 2u) != 0 && res != 0) {
        uint64_t size = ((type & 4u) != 0) ? (uint64_t)a3 : (uint64_t)a2;
        atomic_fetch_add_explicit(&g_window_alloc_count, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&g_window_alloc_bytes, size, memory_order_relaxed);
      }
    }
  }
  serena_malloc_logger_t *prev = atomic_load_explicit(&g_prev_logger, memory_order_acquire);
  if (prev != NULL && prev != serena_malloc_logger) {
    prev(type, a1, a2, a3, res, num_hot_frames_to_skip);
  }
  if (has_key != 0) {
    (void)pthread_setspecific(g_reentry_key, NULL);
  }
}

bool serena_alloc_has_cumulative_counter(void) {
  return true;
}

void serena_alloc_begin_cumulative_window(void) {
  int expected = 0;
  if (!atomic_compare_exchange_strong_explicit(
          &g_window_active, &expected, 1, memory_order_acq_rel, memory_order_acquire)) {
    return;
  }
  pthread_once(&g_reentry_key_once, serena_init_reentry_key);
  atomic_store_explicit(&g_window_alloc_count, 0, memory_order_relaxed);
  atomic_store_explicit(&g_window_alloc_bytes, 0, memory_order_relaxed);
  if (atomic_load_explicit(&g_logger_installed, memory_order_acquire) == 0) {
    serena_malloc_logger_t *current = malloc_logger;
    if (current != serena_malloc_logger) {
      atomic_store_explicit(&g_prev_logger, current, memory_order_release);
      atomic_store_explicit(&g_logger_installed, 1, memory_order_release);
      malloc_logger = serena_malloc_logger;
    } else {
      atomic_store_explicit(&g_logger_installed, 1, memory_order_release);
    }
  }
  atomic_store_explicit(&g_window_thread, pthread_self(), memory_order_release);
}

void serena_alloc_end_cumulative_window(uint64_t *out_count, uint64_t *out_bytes) {
  int expected = 1;
  if (!atomic_compare_exchange_strong_explicit(
          &g_window_active, &expected, 2, memory_order_acq_rel, memory_order_acquire)) {
    if (out_count != NULL) {
      *out_count = 0;
    }
    if (out_bytes != NULL) {
      *out_bytes = 0;
    }
    return;
  }
  atomic_store_explicit(&g_window_thread, NULL, memory_order_release);
  uint64_t count = atomic_load_explicit(&g_window_alloc_count, memory_order_acquire);
  uint64_t bytes = atomic_load_explicit(&g_window_alloc_bytes, memory_order_acquire);
  if (malloc_logger == serena_malloc_logger) {
    serena_malloc_logger_t *prev = atomic_load_explicit(&g_prev_logger, memory_order_acquire);
    malloc_logger = prev;
    atomic_store_explicit(&g_logger_installed, 0, memory_order_release);
  }
  atomic_store_explicit(&g_window_active, 0, memory_order_release);
  if (out_count != NULL) {
    *out_count = count;
  }
  if (out_bytes != NULL) {
    *out_bytes = bytes;
  }
}
#else
bool serena_alloc_has_cumulative_counter(void) {
  return false;
}

void serena_alloc_begin_cumulative_window(void) {}

void serena_alloc_end_cumulative_window(uint64_t *out_count, uint64_t *out_bytes) {
  if (out_count != NULL) {
    *out_count = 0;
  }
  if (out_bytes != NULL) {
    *out_bytes = 0;
  }
}
#endif
