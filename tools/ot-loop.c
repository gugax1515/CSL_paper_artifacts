#define _GNU_SOURCE
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/*
 * ot-loop: a periodic control loop (a PI speed controller) running against a simulated plant.
 *
 * It measures the wake latency, the response time and the deadline misses of each cycle, and adds a plant that keeps
 * moving in real time, so that late cycles show up as a physical error.
 * At the end it prints one summary line with the metrics, and writes one row per release to the CSV file (option -o).
 *
 * One cycle:
 *   1. wake at the absolute release time and record the wake latency;
 *   2. read the plant (the "sensor");
 *   3. compute the PI control law;
 *   4. burn work_ns of CPU time (stands for the rest of the scan: logic, filtering);
 *   5. write the new control output (the "actuator") and record the response time.
 *
 * The control output only changes when a cycle actually runs. Between cycles the plant keeps moving with the
 * real elapsed time, so a late or skipped cycle leaves a stale output and the plant drifts away from its target.
 *
 * Plant (first order):  dx/dt = (u - d - x) / PLANT_TIME_CONSTANT_S
 *     x = plant state, u = control output, d = load disturbance (a step), setpoint = 1.
 * Controller:           u = clamp(KP * error + integral_term, 0, CONTROL_OUTPUT_MAX)
 *                       integral_term += KI * error * nominal_period   (nominal period, as a real controller does)
 *
 * Lateness: if one or more whole periods are already gone at wake-up, those releases are skipped (counted)
 * and the loop resumes at the next release. A miss is a response time above the period. The watchdog trips
 * when the gap between two outputs is above watchdog_periods * period.
 */

#define NS_PER_SECOND 1000000000LL
#define NS_PER_US 1000LL

/* Plant and controller parameters (fixed; chosen so the closed loop is stable and settles in about 0.5 s) */
#define PLANT_STEP_S 0.0001          /* integration step of the plant simulation: 100 us */
#define PLANT_TIME_CONSTANT_S 0.05   /* how fast the plant reacts to the control output */
#define SETPOINT 1.0                 /* the value the controller must hold */
#define KP 2.0                       /* proportional gain */
#define KI 20.0                      /* integral gain, per second */
#define CONTROL_OUTPUT_MAX 3.0       /* actuator limit: the output is clamped to [0, CONTROL_OUTPUT_MAX] */

/* Default run parameters */
#define DEFAULT_PERIOD_US 10000 // 10 ms
#define DEFAULT_WORK_US 1000    // 1 ms
#define DEFAULT_RUN_SECONDS 10.0
#define DEFAULT_DISTURBANCE_TIME_S 3.0
#define DEFAULT_DISTURBANCE_SIZE 0.3
#define DEFAULT_WATCHDOG_PERIODS 2
#define DEFAULT_RT_PRIORITY 10       /* used when -P fifo|rr is given without -p */

/* Everything chosen on the command line */
struct config {
	int cpu;                         /* CPU to pin to, -1 = do not pin */
	int sched_policy;                /* SCHED_OTHER, SCHED_FIFO or SCHED_RR */
	int rt_priority;                 /* priority for FIFO/RR, 0 = use the default */
	long long period_ns;             /* time between two releases */
	long long work_ns;               /* CPU time burned per cycle */
	double run_seconds;              /* length of the run */
	double disturbance_time_s;       /* when the load step hits the plant, seconds after the start */
	double disturbance_size;         /* size of the load step */
	int watchdog_periods;            /* a gap between outputs above this many periods trips the watchdog */
	const char *label;               /* printed at the start of the summary line */
	const char *csv_path;            /* per-cycle CSV file, NULL = none */
};

/* The simulated plant and the error it has accumulated */
struct plant {
	double state;                    /* x: the plant value the controller tries to hold at SETPOINT */
	double time_s;                   /* simulated time reached so far, seconds after the start */
	double disturbance_time_s;
	double disturbance_size;
	double abs_error_integral;               /* integral of |setpoint - x| over the whole run */
	double abs_error_integral_after_step;    /* the same, only after the load step */
	double max_deviation_after_step;         /* largest |setpoint - x| after the load step */
};

/* One entry per cycle, recorded during the run and printed afterwards (no I/O inside the loop) */
struct cycle_log {
	long long *release_offset_ns;    /* release time minus the start of the run */
	long long *wake_latency_ns;      /* time the task actually ran minus release time */
	long long *response_ns;          /* time the work finished minus release time */
	long long *work_cpu_ns;          /* CPU time really spent on the work burst */
	double *plant_state;             /* plant state right after the output was written */
	double *control_output;          /* output written in this cycle */
};

/* Counters of the whole run */
struct counters {
	int cycles_done;
	int releases_skipped;            /* whole periods already gone at wake-up */
	int deadline_misses;             /* response time above the period */
	int watchdog_trips;              /* gap between two outputs above the watchdog limit */
};

static long long timespec_to_ns(const struct timespec *t)
{
	return t->tv_sec * NS_PER_SECOND + t->tv_nsec;
}

static long long monotonic_now_ns(void)
{
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return timespec_to_ns(&now);
}

static int compare_long_long(const void *a, const void *b)
{
	long long x = *(const long long *)a, y = *(const long long *)b;
	return x < y ? -1 : x > y;
}

/* Prints min / p50 / p99 / max in microseconds. Sorts the array in place. */
static void print_distribution(const char *name, long long *values_ns, int count)
{
	if (count <= 0) {
		printf(" %s_us n/a", name);
		return;
	}
	qsort(values_ns, count, sizeof *values_ns, compare_long_long);
	printf(" %s_us min=%lld p50=%lld p99=%lld max=%lld", name,
	       values_ns[0] / NS_PER_US,
	       values_ns[count / 2] / NS_PER_US,
	       values_ns[(int)(count * 0.99)] / NS_PER_US,
	       values_ns[count - 1] / NS_PER_US);
}

/*
 * Moves the plant forward to time target_time_s while the control output stays at control_output.
 * The plant is stepped in PLANT_STEP_S steps; each step also adds to the error totals.
 */
static void plant_advance_to(struct plant *plant, double target_time_s, double control_output)
{
	while (plant->time_s < target_time_s) {
		double remaining_s = target_time_s - plant->time_s;
		double step_s = remaining_s < PLANT_STEP_S ? remaining_s : PLANT_STEP_S;
		int after_step = plant->time_s >= plant->disturbance_time_s; // 1 if the load step is already applied, 0 otherwise
		double disturbance = after_step ? plant->disturbance_size : 0.0;

		plant->state += (control_output - disturbance - plant->state) / PLANT_TIME_CONSTANT_S * step_s;

		double abs_error = SETPOINT - plant->state;
		if (abs_error < 0)
			abs_error = -abs_error;
		plant->abs_error_integral += abs_error * step_s;
		if (after_step) {
			plant->abs_error_integral_after_step += abs_error * step_s;
			if (abs_error > plant->max_deviation_after_step)
				plant->max_deviation_after_step = abs_error;
		}
		plant->time_s += step_s;
	}
}

static void usage(void)
{
	fprintf(stderr,
		"usage: ot-loop [-c cpu] [-P other|fifo|rr] [-p prio] [-T period_us] [-C work_us] [-s seconds]\n"
		"               [-D disturbance_s] [-M disturbance_size] [-w watchdog_periods] [-l label] [-o csv]\n"
		"defaults: no pin, other, T=%d, C=%d, s=%.0f, D=%.0f, M=%.1f, w=%d\n",
		DEFAULT_PERIOD_US, DEFAULT_WORK_US, DEFAULT_RUN_SECONDS, DEFAULT_DISTURBANCE_TIME_S,
		DEFAULT_DISTURBANCE_SIZE, DEFAULT_WATCHDOG_PERIODS);
	exit(1);
}

static void parse_arguments(int argc, char **argv, struct config *config)
{
	int option;

	config->cpu = -1;
	config->sched_policy = SCHED_OTHER;
	config->rt_priority = 0;
	config->period_ns = DEFAULT_PERIOD_US * NS_PER_US;
	config->work_ns = DEFAULT_WORK_US * NS_PER_US;
	config->run_seconds = DEFAULT_RUN_SECONDS;
	config->disturbance_time_s = DEFAULT_DISTURBANCE_TIME_S;
	config->disturbance_size = DEFAULT_DISTURBANCE_SIZE;
	config->watchdog_periods = DEFAULT_WATCHDOG_PERIODS;
	config->label = "ot-loop";
	config->csv_path = NULL;

	while ((option = getopt(argc, argv, "c:P:p:T:C:s:D:M:w:l:o:h")) != -1) {
		switch (option) {
		case 'c': config->cpu = atoi(optarg); break;
		case 'P':
			config->sched_policy = !strcmp(optarg, "fifo") ? SCHED_FIFO
					     : !strcmp(optarg, "rr")   ? SCHED_RR
								       : SCHED_OTHER;
			break;
		case 'p': config->rt_priority = atoi(optarg); break;
		case 'T': config->period_ns = atoll(optarg) * NS_PER_US; break;
		case 'C': config->work_ns = atoll(optarg) * NS_PER_US; break;
		case 's': config->run_seconds = atof(optarg); break;
		case 'D': config->disturbance_time_s = atof(optarg); break;
		case 'M': config->disturbance_size = atof(optarg); break;
		case 'w': config->watchdog_periods = atoi(optarg); break;
		case 'l': config->label = optarg; break;
		case 'o': config->csv_path = optarg; break;
		default: usage();
		}
	}
	if (config->period_ns <= 0 || config->work_ns < 0 || config->run_seconds <= 0)
		usage();
}

/* Pins the process to one CPU and sets the scheduling policy asked for. Returns 0 on success. */
static int apply_cpu_and_scheduler(const struct config *config)
{
	if (config->cpu >= 0) {
		cpu_set_t cpu_set;
		CPU_ZERO(&cpu_set);
		CPU_SET(config->cpu, &cpu_set);
		if (sched_setaffinity(0, sizeof cpu_set, &cpu_set)) {
			perror("sched_setaffinity");
			return -1;
		}
	}

	/* keep the memory resident so page faults do not add delay; a failure only costs predictability */
	if (mlockall(MCL_CURRENT | MCL_FUTURE))
		fprintf(stderr, "warning: mlockall: %s\n", strerror(errno));

	if (config->sched_policy != SCHED_OTHER) {
		struct sched_param param = {
			.sched_priority = config->rt_priority > 0 ? config->rt_priority : DEFAULT_RT_PRIORITY,
		};
		if (sched_setscheduler(0, config->sched_policy, &param)) {
			perror("sched_setscheduler");
			return -1;
		}
	}
	return 0;
}

/* Allocates and zeroes the per-cycle arrays so no allocation or page fault happens inside the loop. */
static int cycle_log_alloc(struct cycle_log *log, int cycle_count)
{
	log->release_offset_ns = calloc(cycle_count, sizeof *log->release_offset_ns);
	log->wake_latency_ns = calloc(cycle_count, sizeof *log->wake_latency_ns);
	log->response_ns = calloc(cycle_count, sizeof *log->response_ns);
	log->work_cpu_ns = calloc(cycle_count, sizeof *log->work_cpu_ns);
	log->plant_state = calloc(cycle_count, sizeof *log->plant_state);
	log->control_output = calloc(cycle_count, sizeof *log->control_output);
	return log->release_offset_ns && log->wake_latency_ns && log->response_ns &&
	       log->work_cpu_ns && log->plant_state && log->control_output ? 0 : -1;
}

/* Burns CPU time (not wall time), so a throttled task shows the throttling in its response time. */
static long long burn_cpu_ns(long long work_ns)
{
	struct timespec start, current;

	clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start);
	do
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &current);
	while (timespec_to_ns(&current) - timespec_to_ns(&start) < work_ns);
	return timespec_to_ns(&current) - timespec_to_ns(&start);
}

/* The control loop itself. Fills the log, the counters and the plant's error totals. */
static void run_control_loop(const struct config *config, int cycle_count, struct plant *plant,
			     struct cycle_log *log, struct counters *counters)
{
	const double nominal_period_s = config->period_ns / (double)NS_PER_SECOND;
	const long long start_ns = monotonic_now_ns();
	const long long end_ns = start_ns + (long long)cycle_count * config->period_ns;
	long long next_release_ns = start_ns + config->period_ns;
	long long last_output_ns = start_ns;
	double control_output = 0.0;   /* the value the actuator holds between cycles */
	double integral_term = 0.0;

	while (next_release_ns < end_ns && counters->cycles_done < cycle_count) {
		int cycle = counters->cycles_done;

		/* 1. wait for the release time and record how late the task actually runs */
		struct timespec release_time = {
			.tv_sec = next_release_ns / NS_PER_SECOND,
			.tv_nsec = next_release_ns % NS_PER_SECOND,
		};
		clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &release_time, NULL);
		long long wake_ns = monotonic_now_ns();
		log->wake_latency_ns[cycle] = wake_ns - next_release_ns; // how late the task actually ran
		log->release_offset_ns[cycle] = next_release_ns - start_ns;

		/* whole periods already gone at wake-up: those releases are skipped, not caught up */
		long long periods_already_gone = (wake_ns - next_release_ns) / config->period_ns;
		counters->releases_skipped += (int)periods_already_gone;
		if (wake_ns - last_output_ns > (long long)config->watchdog_periods * config->period_ns)
			counters->watchdog_trips++;

		/* 2. read the sensor: the plant kept moving while this task was not running */
		plant_advance_to(plant, (wake_ns - start_ns) / (double)NS_PER_SECOND, control_output);
		double error = SETPOINT - plant->state;

		/* 3. PI control law with output clamping and anti-windup (undo the integral step when clamped) */
		integral_term += KI * error * nominal_period_s;
		double new_output = KP * error + integral_term;
		if (new_output < 0)
			new_output = 0;
		if (new_output > CONTROL_OUTPUT_MAX)
			new_output = CONTROL_OUTPUT_MAX;
		if (new_output == 0 || new_output == CONTROL_OUTPUT_MAX)
			integral_term -= KI * error * nominal_period_s;

		/* 4. the rest of the scan: a fixed burst of CPU time */
		log->work_cpu_ns[cycle] = burn_cpu_ns(config->work_ns);

		/* 5. write the actuator; the old output held until this instant */
		long long finish_ns = monotonic_now_ns();
		plant_advance_to(plant, (finish_ns - start_ns) / (double)NS_PER_SECOND, control_output);
		control_output = new_output;
		last_output_ns = finish_ns;

		log->response_ns[cycle] = finish_ns - next_release_ns;
		log->plant_state[cycle] = plant->state;
		log->control_output[cycle] = control_output;
		if (log->response_ns[cycle] > config->period_ns)
			counters->deadline_misses++;
		counters->cycles_done++;

		next_release_ns += (periods_already_gone + 1) * config->period_ns;
	}

	/* let the plant run to the end of the planned time so the error totals cover the whole run */
	plant_advance_to(plant, (double)cycle_count * config->period_ns / NS_PER_SECOND, control_output);
}

/* One row per cycle. Must be called before print_distribution(), which sorts the arrays. */
static int write_csv(const char *path, const struct cycle_log *log, int cycles_done)
{
	FILE *file = fopen(path, "w");
	if (!file) {
		perror(path);
		return -1;
	}
	fprintf(file, "cycle,release_us,wake_us,resp_us,work_cpu_us,x,u\n");
	for (int i = 0; i < cycles_done; i++)
		fprintf(file, "%d,%lld,%lld,%lld,%lld,%.5f,%.4f\n", i,
			log->release_offset_ns[i] / NS_PER_US, log->wake_latency_ns[i] / NS_PER_US,
			log->response_ns[i] / NS_PER_US, log->work_cpu_ns[i] / NS_PER_US,
			log->plant_state[i], log->control_output[i]);
	fclose(file);
	return 0;
}

static void print_summary(const struct config *config, const struct counters *counters,
			  struct cycle_log *log, const struct plant *plant)
{
	printf("%s: n=%d skipped=%d misses(resp>T)=%d watchdog_trips=%d", config->label,
	       counters->cycles_done, counters->releases_skipped, counters->deadline_misses,
	       counters->watchdog_trips);
	print_distribution("wake", log->wake_latency_ns, counters->cycles_done);
	printf(" |");
	print_distribution("resp", log->response_ns, counters->cycles_done);
	printf(" | iae=%.4f iae_after_step=%.4f maxdev_after_step=%.4f final_err=%.4f\n",
	       plant->abs_error_integral, plant->abs_error_integral_after_step,
	       plant->max_deviation_after_step, SETPOINT - plant->state);
}

int main(int argc, char **argv)
{
	struct config config;
	struct plant plant = { 0 };
	struct cycle_log log;
	struct counters counters = { 0 };

	parse_arguments(argc, argv, &config);

	int cycle_count = (int)(config.run_seconds * NS_PER_SECOND / config.period_ns);
	if (cycle_count < 2)
		usage();

	plant.disturbance_time_s = config.disturbance_time_s;
	plant.disturbance_size = config.disturbance_size;

	if (apply_cpu_and_scheduler(&config))
		return 1;
	if (cycle_log_alloc(&log, cycle_count)) {
		fprintf(stderr, "out of memory\n");
		return 1;
	}

	run_control_loop(&config, cycle_count, &plant, &log, &counters);

	if (config.csv_path && write_csv(config.csv_path, &log, counters.cycles_done))
		return 1;
	print_summary(&config, &counters, &log, &plant);
	return 0;
}
