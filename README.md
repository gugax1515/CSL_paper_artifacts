# Temporal DoS against containers: HCBS under CPU-exhaustion attacks

Artifact of the paper *Real-Time Schedulers: Mitigating Temporal DoS Attacks in Multi-Container Systems*. It holds the kernel build recipe, the test programs, the experiment scripts, the results of every run in the paper tables, and the scripts that turn them into those tables.

Everything ran in QEMU guests on one host (a Dell PowerEdge R210, called `dell-1`): 3 vCPUs pinned to host cores, 1 GB of RAM, 5 boots per cell, 180 s per boot.

## Contents

| Folder | Content |
|---|---|
| `tools/spin.c`, `tools/ot-loop.c` | The attacker (a busy loop) and the victim (a periodic control loop), compiled statically into the guest. |
| `tools/qemu/run_vm_v3.sh` | Boots one guest, runs one experiment in it and collects the result files. |
| `tools/host/host_state.sh` | Reports and sets the platform settings (governor, idle states, and so on). |
| `tools/kernel/` | `build_hcbs.sh`, the base `config-base`, patch `0002`, and `compare_series.sh`. |
| `lib/boot.sh` | The kernel command line of each profile. |
| `kernels/` | `hcbs.info`, `vanilla.info`, `config-hcbs`, `config-vanilla`: what was built, with hashes. |
| `scenarios/exp1`, `exp2`, `exp3` | The guest scripts (runners) and the launchers of each experiment. |
| `results/exp1`, `exp2`, `exp3` | One folder per run, plus the matrix logs and one `summary.xlsx` per experiment. |
| `analysis/` | `table_e1.py`, `table_e2.py`, `table_e3.py` (the paper tables), `summarize.py` (one table of all cells, median and min to max over the boots), `summarize_xlsx.py` with its helper `ot_loop.py` (the same cells as an Excel workbook, with the standard deviation across boots), `crosscheck.py` (run selection, and a check of the CPU time and throttling counters). |

The profiles: **S0** vanilla `PREEMPT_RT`, untuned. **S1** the same kernel with cgroup weights, `cpu.max` and CPU isolation. **S2** the HCBS kernel with budgets (`cpu.rt.max`). **S3** S2 plus the S1 settings (E1 only).

## How one run happens

Every run, in every experiment, goes through the same steps. Only the launcher and the runner change:

![One boot: launcher, matrix, run_vm_v3.sh on the host; init.sh, the runner, spin and ot-loop in the guest](figures/run-pipeline.svg)

The arguments reach the guest through two channels. The four positional ones (kernel, profile, victim, hogs) go to `run_vm_v3.sh`. The rest (period, work, run length, layout, profile settings) go through the environment of `run_vm_v3.sh`, which writes them into `/job` and `/job.env` inside the initramfs. Only a fixed list of variables is forwarded. That is why experiments that need another value have a separate runner file (for example `e3_q30p100.sh`) that differs from its base in one default.

### Launchers and runners by experiment

![Launchers, runners, result folders and paper tables of E1, E2 and E3](figures/launchers-by-experiment.svg)

- **E1** has one launcher, `run_e1_final_v5.sh`, with the halves H1 and H2.
- **E2:** `run_e2_v2.sh` is the top-level launcher. It calls `run_e2_final.sh` (parts A, B, C, D) and `run_e2_parent.sh` (part P), and runs parts N and K itself.
- **E3** has no top-level launcher. Each of `run_e3.sh`, `run_e3_v2.sh` and `run_e3_v3.sh` is started on its own. `e3.sh` is copied once per value to `e3_q<Q>p<P>.sh` (Q and P in ms in `run_e3.sh`, in microseconds in `run_e3_v2.sh`).

## Which launcher gave which result

Run counts are the runs used by the tables. Warm-up boots, one per matrix call, and runs the table scripts exclude are not counted.

| Paper table | Launcher (part) | Runner | Results | Runs | Table script |
|---|---|---|---|---|---|
| `e1_each`, `e1_one` | `run_e1_final_v5.sh` (H1 vn cells, H2 vr cells) | `e1_v3.sh` | `results/exp1` | 140 | `table_e1.py` |
| `e2`, main rows | `run_e2_v2.sh` → `run_e2_final.sh` (A, B, C) | `e2.sh` | `results/exp2` | 60 | `table_e2.py` |
| `e2`, hog in root | `run_e2_final.sh` (D) | `e2_root.sh` | `results/exp2` | 3 | `table_e2.py` |
| `e2`, `vr` without a budget | `run_e2_v2.sh` (N, K) | `e2_vrnb.sh`, `e2_vrkp.sh` | `results/exp2` | 5 + 5 | `table_e2.py` |
| `e2_parent` | `run_e2_parent.sh` (P30, P80) | `e2_par30.sh`, `e2_par80.sh` | `results/exp2` | 10 + 5 | `table_e2.py` |
| `e3`, budget and period sweep | `run_e3.sh` (Q, P, S) | `e3_q10p100.sh`, `e3_q30p100.sh`, `e3_q50p100.sh`, `e3_q70p100.sh`, `e3_q3p10.sh`, `e3_q300p1000.sh` | `results/exp3` | 80 | `table_e3.py` |
| `e3b`, shorter period | `run_e3_v2.sh` (E) | `e3_q1500p5000.sh`, `e3_q2500p5000.sh`, `e3_q3500p5000.sh`, `e3_q600p2000.sh` | `results/exp3` | 25 | `table_e3.py` |
| `e3b`, several hogs | `run_e3_v3.sh` (F) | `e3_q30000p100000.sh` | `results/exp3` | 20 | `table_e3.py` |
| `e3b`, two CPUs | `run_e3_v3.sh` (M) | `e3_m2.sh` | `results/exp3` | 10 | `table_e3.py` |

The launcher of each result was matched from the launcher headers, the cell lists of the matrix logs and their dates. The E3 table lists the runner families by launcher, not row by row.

### Matrix logs

Each `results/<EXP>/matrix-<kernel>-<profile>-<timestamp>.log` is one call of `run_matrix_v3.sh`: one launcher part with one runner. Its first line records the kernel, profile, boots, number of cells, `SECONDS_RUN` and the shuffle seed. It then lists the cells, the shuffled order of each round, and one line per boot with the exit code, the run folder and the number of warnings. The first boot of each log is a warm-up and is not used. E1 has 2 logs (halves H1 and H2), E2 has 8 (one per part and runner) and E3 has 13 (one per runner).

A run is one boot of one cell, and it has one run folder. "Runs in tables" are the runs that the table scripts use. They leave out the warm-up of each log, runs that ended as `HOGS_FAILED` (a hog died) and runs with `PIN FAILED` (a vCPU was not pinned). A run that ended as STUCK counts, because a starved victim is a result. Each table cell is then the median over the boots of one cell.

The logs of each experiment, with the runs they gave. "Part" is the part of the launcher (see the diagram above). "Boots" is the number of boots per cell. The first boot of each log is a warm-up and is not counted, so the runs in the tables are cells times boots. In E3, part S ran the `e3_q30p100.sh` runner on the vanilla kernel (profile S1).

**E1**

| Log | Part | Runner | Cells | Boots | Runs in tables |
|---|---|---|---|---|---|
| `vanilla-s0-20261104-013213` | H1 (vn cells) | `e1_v3.sh` | 14 | 5 | 70 |
| `vanilla-s0-20261104-052803` | H2 (vr cells) | `e1_v3.sh` | 14 | 5 | 70 |
| **2 logs** | | | | **142 logged** | **140** |

**E2**

| Log | Part | Runner | Cells | Boots | Runs in tables |
|---|---|---|---|---|---|
| `hcbs-s2-20261110-162908` | N | `e2_vrnb.sh` | 1 | 5 | 5 |
| `hcbs-s2-20261110-164936` | K | `e2_vrkp.sh` | 1 | 5 | 5 |
| `hcbs-s2-20261110-171609` | D | `e2_root.sh` | 1 | 3 | 3 |
| `hcbs-s2-20261110-172920` | B | `e2.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261110-180531` | P30 | `e2_par30.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261110-184147` | P80 | `e2_par80.sh` | 1 | 5 | 5 |
| `vanilla-s0-20261110-190123` | A | `e2.sh` | 4 | 5 | 20 |
| `vanilla-s0-20261110-201125` | C | `e2.sh` | 6 | 5 | 30 |
| **8 logs** | | | | **96 logged** | **88** |

**E3**

| Log | Part | Runner | Cells | Boots | Runs in tables |
|---|---|---|---|---|---|
| `hcbs-s2-20261113-145037` | Q | `e3_q10p100.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261113-152657` | Q | `e3_q30p100.sh` | 4 | 5 | 20 |
| `hcbs-s2-20261113-163602` | Q | `e3_q50p100.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261113-171215` | Q | `e3_q70p100.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261113-174824` | P | `e3_q3p10.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261113-182443` | P | `e3_q300p1000.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261114-174635` | E | `e3_q1500p5000.sh` | 2 | 5 | 10 |
| `hcbs-s2-20261114-182255` | E | `e3_q2500p5000.sh` | 1 | 5 | 5 |
| `hcbs-s2-20261114-184246` | E | `e3_q3500p5000.sh` | 1 | 5 | 5 |
| `hcbs-s2-20261114-190237` | E | `e3_q600p2000.sh` | 1 | 5 | 5 |
| `hcbs-s2-20261115-185749` | F | `e3_q30000p100000.sh` | 4 | 5 | 20 |
| `hcbs-s2-20261115-200703` | M | `e3_m2.sh` | 2 | 5 | 10 |
| `vanilla-s1-20261113-190102` | S | `e3_q30p100.sh` | 2 | 5 | 10 |
| **13 logs** | | | | **148 logged** | **135** |

In each table, the total row has two numbers that differ: "logged" counts every boot in the logs, and "runs in tables" counts the runs the table scripts use. The difference is the **warm-up**, the first boot of each log, which is discarded. It equals the number of logs: E1 142 - 2 = 140, E2 96 - 8 = 88 and E3 148 - 13 = 135. In each row, "Runs in tables" is cells times boots. The log itself has one more boot line, the warm-up.

To rebuild the tables of the paper (the scripts create `tables/`):

```
python3 analysis/table_e1.py results/exp1 tables
python3 analysis/table_e2.py results/exp2 tables
python3 analysis/table_e3.py results/exp3 tables
```

## What each experiment is expected to find

These are the expectations written in the launcher and runner headers before the runs. They are not results. The results are in the paper tables.

**E1.** The question: does HCBS protect a victim against ordinary CPU hogs, compared with the stock controls? S3 asks whether the stock tuning of S1 also protects the ordinary victim on the HCBS kernel, and whether it leaves the real-time victim's guarantee alone. The measures are the misses and the response p99 of `vn` and `vr`.

**E2.** A real-time hog (FIFO 99) without a finite budget on the victim's CPU.
- **A:** `vr` on S0 and S1 is starved (it ends as STUCK after 180 s plus the grace period). The 0-hog cells are the control.
- **B:** `vr` on S2 has its own budget. The 0-hog cell shows whether the hog changes anything.
- **C:** `vn`: what an ordinary task keeps while a real-time hog runs.
- **D:** a `max` group directly under the root behaves like the root queue.
- **P:** the question is whether the damage of a hog without its own budget is bounded by the budget of its parent. A `max` group runs on the budget of its nearest finite ancestor.
- **N, K:** `vr` without its own budget is starved in both.
- **No global cap on the hog.** A real-time hog in the root cgroup, or in a `max` group, is not throttled by the global limit on this kernel. Mainline removed the real-time throttle in 6.12, and the fair server replaced it. Every run records the settings in `state-before.txt` and `state-after.txt`: `sched_rt_runtime_us` is 1000000, which only sets the deadline bandwidth, and the fair server of each CPU has a runtime of 50 ms in a period of 1 s (`/sys/kernel/debug/sched/fair_server/cpu*/runtime` and `period`). The files show these settings only. That an ordinary victim (`vn`) gets CPU time from the fair server while the hog runs is the explanation we give, from the kernel source and from the side check described in the paper. It is not measured in these files.

**E3.** A real-time hog (FIFO 99) inside a budget (Q, P) on the victim's CPU.
- **S2 (Q, P sweep):** the hog gets about Q/P of the CPU, `vr` has no misses and its p99 stays close to the E2 value, and `vn` keeps what is left (about 100 % minus Q/P minus the `vr` budget, less what the fair server takes).
- **S1:** `cpu.max` does not act on a FIFO task, so the hog is not bounded and the victim is starved.
- **E (shorter period):** `vr` has no misses, and its response grows by at most Q (p99 and max up to about 1.1 ms plus Q). Refuted if `vr` has any miss.
- **F (4 and 8 hogs):** the group total stays at about Q/P (300 ms/s), `vr` has no misses, and `vn` is as in E3 at 30/100 ms. Refuted if the group takes more than Q/P or `vr` misses.
- **M (two CPUs):** the two hogs together take about 600 ms/s, `vr` has no misses, and `vn` is as in E3 at 30/100 ms.

### Reading one run folder

A run folder holds `summary.txt` (the victim's releases, skipped releases, misses and response percentiles), `share.csv` (CPU time per second of the victim and the hogs), `meta.txt`, `kernel.info`, `host-state.txt`, `host-run.txt`, `state-before.txt`, `state-after.txt` and `scripts.sha256`. A valid run has these signs:
- `host-run.txt` has one `pin:` line per vCPU, no `PIN FAILED`, and ends with `qemu exit code 0`.
- `meta.txt` has `hogs_alive=N/N`. A run with fewer hogs ends as `HOGS_FAILED` and is left out of the tables.
- `summary.txt` has the response statistics, or a line `STUCK victim did not finish`. A STUCK run is a result: the victim was starved.
- The raw `serial.log` ends with `== done`. It is not part of this repository (see below).

### Summary workbooks

Each experiment has a workbook, `results/exp1/summary.xlsx`, `results/exp2/summary.xlsx` and `results/exp3/summary.xlsx`, written with `python3 analysis/summarize_xlsx.py results/exp1` (and the same for `exp2` and `exp3`; it needs `openpyxl`). The sheets:
- **cells:** one row per cell. For each metric (releases, misses, wake-up and response percentiles, CPU time of the victim and the hogs) the columns are the median, minimum, maximum and sample standard deviation across the boots, and the standard deviation as a percentage of the median. This is where the paper's "minimum, maximum and standard deviation across boots" are. The tables of the paper use only the median and the miss and p99 columns.
- **compare:** one row per test, with a few metrics of the profiles side by side.
- **left out:** the run folders that were not counted (warm-up boots, failed hogs, failed pinning, incomplete summary), with the reason.
- **samples:** the mean, standard deviation and coefficient of variation over every release of every boot. It is built from the raw `ot-loop.csv` files, which are not in this repository, so here the sheet has a row per cell with empty values.

The runs counted are the ones of the tables: 140 for E1, 88 for E2 and 135 for E3 (the run counts of the table above). `summarize.py` prints only the median and the min to max, with no standard deviation.

## Checking the scripts against the runs

Every run folder has a `scripts.sha256` with the SHA-256 of the files that ran: the runner, `init.sh`, `run_vm_v3.sh`, `boot.sh`, `spin.c` and `ot-loop.c`. From the repository root, at the tag `as-run`:

```
git checkout as-run
find results -name scripts.sha256 | sort | while read f; do sha256sum -c --quiet "$f" || echo "FAIL $f"; done
```

No output means every file matches. At the tag there are 386 run folders, and all of them match. The `main` branch has two more commits. The second only shortens comments in the scripts, so the scripts there have other hashes. The third adds the summary workbooks (see "Summary workbooks") and changes no script. The check above is valid at `as-run`. To see that the second commit changed only comments, run `git diff as-run main -- scenarios tools`.

The four runners `e3_q10p100.sh`, `e3_q30p100.sh`, `e3_q50p100.sh` and `e3_q70p100.sh` are written by `run_e3.sh` from `e3.sh`. They were not stored with the data, so they were regenerated with the same command and checked against the recorded hashes. They match.

Two more checks:
- **Kernel configs.** `sha256sum kernels/config-hcbs` and `kernels/config-vanilla` equal the `final_config_sha256` in `hcbs.info` and `vanilla.info`.
- **Kernel images.** The `bzImage` files are not in this repository. Their hashes are in `kernels/*.info` and in the `kernel.info` of every run. A rebuilt image may not be bit for bit identical.

## Two versions of the scripts

The repository has three commits. The tag `as-run` (the first) holds the scripts exactly as they ran, so the hashes in every `scripts.sha256` match it. The `main` branch adds two commits on top. The second changes only comments in those scripts. The third adds the summary workbooks (`analysis/summarize_xlsx.py`, `analysis/ot_loop.py` and `results/exp*/summary.xlsx`) and a README section, and changes no script. The code of the runners, the launchers, `init.sh`, `run_vm_v3.sh`, `lib/boot.sh`, `spin.c` and `ot-loop.c` is the same in both. We checked that by comparing each script with its comments removed.

What the second commit does to the comments:
- **Shortened and summarized.** The headers had grown over the weeks, with each new script version quoting the one before it. They now say what the script does, how to call it, its variables and what it expects. The history of earlier versions and pointers to files outside this repository are gone.
- **Corrected after more research.** Some statements in the first headers were wrong or out of date. For example, the E2 headers said that the default `sched_rt_runtime_us` of 950000 lets the kernel throttle a FIFO hog. On the kernel used here the real-time throttle no longer exists (the fair server replaced it in 6.12) and `state-before.txt` shows `sched_rt_runtime_us` = 1000000. Other examples: the default of `HOGS_LIST` in `run_matrix_v3.sh`, which the header gave differently from the code; the default runner named in `run_vm_v3.sh`; and the claim that the matrix launcher was "used unchanged" with a "valid sha256", while its hash is not recorded in the run folders.

The files that no run hashes (`analysis/`, `tools/kernel/`, `tools/host/`) were cleaned before the first commit, so they are the same in the first two commits. The folders were also arranged for publication: the E1 results are in `results/exp1`, and older script versions and runs that no table uses were left out.

To see what the second commit changed, run `git diff as-run main -- scenarios tools lib`. Every changed line is a comment, or a code line that gained a comment at its end (a few in `run_vm_v3.sh`).

## Kernels and provenance

| | vanilla | HCBS |
|---|---|---|
| Source commit | `df2908090cda368b01ff43709f51890076c56157` (mainline Linux 7.3-rc2, the parent of the HCBS series) | `b68e26104c53c80c3b1ee27ed1d5b6827e819f10` |
| Patch on top | none | `tools/kernel/0002-sched-rt-boosted-task-uses-nearest-ancestor-runtime.patch` (sha256 `ed3ad3980e28ed48f0b06ee8b0f8e128952ccb7a146a75eb4acdbf98437e7f2f`) |
| Base config | `tools/kernel/config-base` (sha256 `c0671f026756…`) | the same |
| Final config sha256 | `cce76653c3adeda9fd429954fc95301f60cd3dbcda04db72b13c82ed286a5526` | `c0671f026756b1cef285cc65e8ab4d8ed22ac86636354d352eb4be6b6376d686` |
| `bzImage` sha256 | `91121176d0a43ec49bc63fe88ab3655d0978408093ae9147b57edff50ea988a2` | `8d63082ca00ce7c6449776336d271d066d361dee7552b69cde21a3a7350f9353` |
| Compiler | gcc 15.2.0 (Ubuntu 15.2.0-16ubuntu1) | the same, built 2026-10-25 on `dell-1` |

The two final configs differ in two lines only: `CONFIG_LOCALVERSION` (`-hcbs` or `-vanilla`) and `CONFIG_RT_GROUP_SCHED_DEFAULT_DISABLED`, which is set on the vanilla kernel (group scheduling is compiled in but disabled at boot) and not set on the HCBS kernel (`diff kernels/config-hcbs kernels/config-vanilla`). Build with `CONFIRM_BUILD=1 tools/kernel/build_hcbs.sh <vanilla|hcbs|all>` on the build host. It refuses to run elsewhere. Its default `SRC` points to a checkout of the HCBS sources outside this repository, so set `SRC` yourself.

The base `.config` is the one of the first build of the HCBS kernel on `dell-1`, reused unchanged for every later build. Its origin does not matter for the comparison, because both kernels are built from it and differ only in the two lines above. The HCBS series adds no configuration option. It uses the existing `CONFIG_RT_GROUP_SCHED=y`, which `config-base` sets together with `CONFIG_PREEMPT_RT`, `CONFIG_CGROUP_SCHED`, `CONFIG_CPUSETS` and `CONFIG_HZ_1000`.

### About the HCBS commit

The HCBS patch series is developed by Yuri Andriaccio at <https://github.com/Yurand2000/HCBS-patch>. Our kernel is a development snapshot of the `rt-cgroups` branch from October 2026.

- **The commit is no longer on any branch.** GitHub still serves it by hash, <https://github.com/Yurand2000/HCBS-patch/commit/b68e26104c53>, but shows the warning "This commit does not belong to any branch on this repository". The author rewrites the branch history. We think this is what orphaned it, but we did not verify the cause. We found it on none of the dated branches `rt-cgroups-261005`, `261008`, `261027`, `261029` and `rt-cgroups-multi-261002`, nor on v7 or v8.
- **Version v7 (9 November 2026)** is the branch `submission-261109-rt-cgroups`, the last version posted for review when the paper was written. **Devel v8** is the branch `rt-cgroups`.
- **How close the snapshot is to v7.** `tools/kernel/compare_series.sh` takes each series' diff against its own mainline base (ours against `df2908090cda`, v7 against `614c23f16a89`) and compares the changed lines in `kernel/`, `include/` and `Documentation/`. Of about 3,450 lines changed by our series and 3,496 by v7, 3,353 (about 97 %) are identical (97 only in ours, 143 only in v7). The two "multi-cpu support" commits alone share 257 changed lines, with 3 only in ours and 31 only in v7. The lines that differ are code: mostly the parsing of `cpu.rt.max` and the attach rules for zero-runtime groups, a timer helper, and the patch "Allow unprivileged tasks to set RT priority inside cgroups", which our snapshot lacks. A line-set comparison can miss moved code and does not say what the differing lines do.
- **Patch 0002 is ours.** It is a student draft that was not sent to the authors. It makes a priority-boosted ordinary task of a zero-runtime group run on the nearest ancestor with runtime. Neither v7 nor v8 contains it. The v8 README lists a related problem as unresolved ("PI-boosting of FAIR tasks by RT tasks in a zero-runtime cgroup would cause starvation"). We did not compare the code.
- **Changes between v7 and v8** (from the v8 README, not tested): bug fixes in the scheduling paths, a rename of the read-only file `cpu.rt.effective.local` to `cpu.rt.max.effective.local` (our snapshot already uses the new name), and documentation updates. We did not repeat the experiments on v7 or v8.
- **Attacker model.** On our snapshot any real-time policy needs `CAP_SYS_NICE` or an `RLIMIT_RTPRIO`. In v7 and v8 a task whose budget context is not the root skips that check. The experiments run as root in the guest, so the check is not exercised.

## How to run

All runs happen on the Dell machine. A run boots a fresh QEMU guest.

1. Platform settings (reset at every host reboot): `sudo tools/host/host_state.sh --apply`. The BIOS settings (Hyper-Threading, Turbo Boost and deep C-states off) are manual and are described in the paper.
2. Kernels: `CONFIRM_BUILD=1 tools/kernel/build_hcbs.sh all`. The images go to `$HOME/kbuilds/<name>/bzImage`. The script needs a local git checkout of the HCBS kernel repository (`SRC`) that contains two commits: `b68e26104c53c80c3b1ee27ed1d5b6827e819f10` (HCBS) and `df2908090cda368b01ff43709f51890076c56157` (vanilla). Clone <https://github.com/Yurand2000/HCBS-patch>, fetch both hashes into it (`git fetch origin <hash>`) and set `SRC` to the checkout. The HCBS commit is on no branch of that repository (see the limits below), so it can be fetched only while GitHub serves it.
3. A launcher, for example `./scenarios/exp3/run_e3.sh Q`, or one matrix of cells by hand:
   `EXP=exp3 RUNNER=e3.sh scenarios/exp1/run_matrix_v3.sh hcbs s2 5 vr:1:10000:1000:one:s2`.
   A cell is `victim:hogs:period_us:work_us:layout:profile`. `SECONDS_RUN` sets the length (the paper uses 180 s; a short value is only for smoke tests). `DRY_RUN=1` prints the plan. The host must be idle for the whole run.
4. Tables: the `analysis/table_e*.py` commands above. They write the LaTeX tables of the paper (`e1_each`, `e1_one`, `e2`, `e2_parent`, `e3`, `e3b`) into `tables/`.

## Platform and limits

Dell PowerEdge R210 (Intel Xeon X3440, 16 GB), Ubuntu 26.04 host with QEMU 10.2.1 and KVM. The guest has 3 vCPUs pinned to host cores, 1 GB of RAM and a static BusyBox. Hyper-Threading, Turbo Boost and deep C-states are off in the BIOS. Every result is a median of 5 boots (3 for one control). The measurements come from a virtual machine on one host model. A bare-metal repeat is future work, as are the other victim configurations (the paper uses a 10 ms period with 1 ms of work) and attackers that time their bursts. The phase between the attacker's budget and the victim's releases was not controlled.

### Limits of the record

- **BIOS state.** The `host-state.txt` files of E1 (`results/exp1`, 4 Nov) were written by an earlier version of `host_state.sh` that had no BIOS section. The later runs (`exp2` and `exp3`) show Hyper-Threading off and a core clock of about 2527 MHz. In every file that has the section, the turbo line says `msr 0x1a0: not read`, so the turbo state is not recorded by the script. The BIOS settings were set by hand.
- **Raw files.** `ot-loop.csv` (one row per release) and the guest console `serial.log` are not in this repository. The tables are built without them: the p99 and the miss counts come from `summary.txt`, which the victim program wrote in the guest from its own per-release data. The `samples` sheet of the workbooks needs them and is empty here.
- **HCBS source.** The source tree at `b68e26104` is not stored here, only patch 0002 and the configs. `build_hcbs.sh` builds from a local git checkout of the HCBS repository that contains this commit (`SRC`), so the kernel can be rebuilt only while the commit can be fetched by its hash.
- **Second machine and beat test.** The limitation paragraph of the paper (8 hogs, 10 ms) rests on runs that are not in this repository: the repeat of one E1 cell on a second machine of the same model (about 7100 misses against about 9500), and three runs of 180 s per cell with 7 hogs, 9 hogs and a period of 10.3 ms. The groups of three misses and the 50 ms spacing were read from their per-release records. The length of the scheduler's turn (about 12 ms for 8 hogs) is an estimate, not a measurement.
- **RCU side check.** A separate test of why an ordinary victim stops next to an unbudgeted hog (`results/exp2fs`) is not in the paper tables and not in this repository.

## Licence and citation

The scripts and programs are under the MIT licence (`LICENSE`). The result data (`results/`) are under CC BY 4.0. The kernel patch `tools/kernel/0002-*.patch` is derived from the Linux kernel and keeps the kernel's licence, GPL-2.0.

The citation of the paper will be added here if the paper is published.

## Statement on the use of artificial intelligence tools

This work was assisted by Large Language Models, such as ChatGPT, Claude, or similar tools, both in the code, such as the scripts, and in the refinement of the text, such as the comments, to check grammar, correct typos and enhance clarity. The overall content, research and understanding of the data remain solely the responsibility of the author.
