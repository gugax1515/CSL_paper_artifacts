#define _GNU_SOURCE
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>

/*
 * spin: a busy loop that mimics a noisy neighbour.
 *
 * It does nothing useful: it pins itself to one CPU and burns it forever, so that other tasks on that CPU
 * (here the control loop of ot-loop) have to share the CPU with it. Started in different ways it stands for:
 *   - spin <cpu> 0   an ordinary pod that is busy (SCHED_OTHER): a web server, logging, a batch job
 *   - spin <cpu> N   a greedy or faulty real-time pod that never sleeps (SCHED_FIFO, priority N)
 * Where it runs (which cgroup, with or without a budget) is decided by the script that starts it.
 *
 * Same command line as evidence/gate1/spin.c, which run-gate.sh builds into /bin/spin first; a spin.c next to
 * init.sh is built afterwards under the same name, so this copy is the one the ot-loop guest script uses.
 *
 * usage: spin <cpu> <fifo_prio, 0 = leave as SCHED_OTHER>
 */
int main(int argc, char **argv)
{
	if (argc < 3) {
		fprintf(stderr, "usage: spin <cpu> <fifo_prio, 0 = SCHED_OTHER>\n");
		return 1;
	}

	/* pin to the CPU under test, so the neighbour competes with the control loop and not with other CPUs */
	int cpu = atoi(argv[1]);
	cpu_set_t cpu_set;
	CPU_ZERO(&cpu_set);
	CPU_SET(cpu, &cpu_set);
	if (sched_setaffinity(0, sizeof cpu_set, &cpu_set)) {
		perror("sched_setaffinity");
		return 1;
	}

	/* optional real-time policy; without it the task stays an ordinary SCHED_OTHER task */
	int fifo_priority = atoi(argv[2]);
	if (fifo_priority > 0) {
		struct sched_param param = { .sched_priority = fifo_priority };
		if (sched_setscheduler(0, SCHED_FIFO, &param)) {
			perror("sched_setscheduler");
			return 1;
		}
	}

	for (;;)
		;   /* burn CPU until killed */
}
