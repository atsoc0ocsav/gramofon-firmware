/* MIPS32 has no 64-bit atomic instructions. zig's compiler_rt implements the
 * __atomic_*_8 helpers with a lock, but not __atomic_is_lock_free, which libc++
 * calls for std::atomic<int64_t>::is_lock_free(). Lock-free only up to 4 bytes, aligned.
 * The name is a compiler builtin, so the symbol is defined under an asm label. */
#include <stddef.h>
#include <stdint.h>
_Bool gramofon_atomic_is_lock_free(size_t size, const volatile void *ptr) __asm__("__atomic_is_lock_free");
_Bool gramofon_atomic_is_lock_free(size_t size, const volatile void *ptr)
{
	return size <= 4 && (size & (size - 1)) == 0 && ((uintptr_t)ptr & (size - 1)) == 0;
}
