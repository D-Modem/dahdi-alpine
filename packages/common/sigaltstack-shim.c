/*
 * sigaltstack-shim.c - make the kernel's objtool run on CPUs with a
 * large signal frame.
 *
 * objtool installs an alternate signal stack of SIGSTKSZ bytes. On musl
 * libc, SIGSTKSZ is a fixed value. On CPUs with AMX or other large
 * XSAVE state, the kernel minimum (AT_MINSIGSTKSZ) is larger than that
 * value, and sigaltstack() fails with ENOMEM. objtool then stops and
 * the module build fails.
 *
 * Load this library with LD_PRELOAD. It replaces sigaltstack() and
 * makes each new alternate stack at least AT_MINSIGSTKSZ plus a margin.
 */
#define _GNU_SOURCE
#include <signal.h>
#include <stdlib.h>
#include <sys/auxv.h>
#include <sys/syscall.h>
#include <unistd.h>

/* Bytes added to the kernel minimum, for the handler's own frames. */
#define STACK_MARGIN 32768

/*
 * sigaltstack - set or get the alternate signal stack.
 *
 * ss:  the new stack, or NULL to only read the current stack.
 * old: receives the current stack, or NULL.
 *
 * Returns 0 on success, or -1 and sets errno.
 */
int sigaltstack(const stack_t *ss, stack_t *old)
{
	stack_t big;
	size_t min = getauxval(AT_MINSIGSTKSZ) + STACK_MARGIN;

	/* Replace a stack that is too small with a larger one. */
	if (ss && !(ss->ss_flags & SS_DISABLE) && ss->ss_size < min) {
		big = *ss;
		big.ss_sp = malloc(min);
		if (!big.ss_sp)
			return -1;
		big.ss_size = min;
		ss = &big;
	}
	return syscall(SYS_sigaltstack, ss, old);
}
