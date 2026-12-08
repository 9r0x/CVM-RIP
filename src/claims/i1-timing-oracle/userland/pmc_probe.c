#include "npfsm.h"

#include <errno.h>
#include <getopt.h>
#include <inttypes.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop;
static void on_sig(int s) { (void)s; g_stop = 1; }

int main(int argc, char **argv)
{
	uint32_t pid = 0, watchdog_ms = 1000, r_count = 0, entry_count = 0;
	uint64_t alpha = 0, beta = 0, r_base = 0, max_events = 0, entry_base = 0;
	int quiet = 0;
	uint64_t clean_max = 512;
	int64_t expected_ord = -1;
	int do_release = 0;
	int match_clean = 0;
	int a_first = 0;
	int entry_np = 1;

	static const struct option opts[] = {
		{"pid", 1, 0, 'p'},   {"alpha", 1, 0, 'a'}, {"beta", 1, 0, 'b'},
		{"r-base", 1, 0, 'R'}, {"r-count", 1, 0, 'C'},
		{"entry-base", 1, 0, 'e'}, {"entry-count", 1, 0, 'E'},
		{"watchdog-ms", 1, 0, 'w'}, {"max-events", 1, 0, 'm'},
		{"clean-max", 1, 0, 'M'},
		{"expected-ord", 1, 0, 'O'}, {"release", 0, 0, 'r'},
		{"match-clean", 0, 0, 'c'},
		{"a-first", 0, 0, 'A'}, {"no-entry-np", 0, 0, 'N'},
		{"quiet", 0, 0, 'q'}, {0, 0, 0, 0}
	};
	int c;
	while ((c = getopt_long(argc, argv, "p:a:b:R:C:e:E:w:m:M:O:rcq", opts, NULL)) != -1) {
		switch (c) {
		case 'p': pid = strtoul(optarg, NULL, 0); break;
		case 'a': alpha = strtoull(optarg, NULL, 0); break;
		case 'b': beta = strtoull(optarg, NULL, 0); break;
		case 'R': r_base = strtoull(optarg, NULL, 0); break;
		case 'C': r_count = strtoul(optarg, NULL, 0); break;
		case 'e': entry_base = strtoull(optarg, NULL, 0); break;
		case 'E': entry_count = strtoul(optarg, NULL, 0); break;
		case 'w': watchdog_ms = strtoul(optarg, NULL, 0); break;
		case 'm': max_events = strtoull(optarg, NULL, 0); break;
		case 'M': clean_max = strtoull(optarg, NULL, 0); break;
		case 'O': expected_ord = strtoll(optarg, NULL, 0); break;
		case 'r': do_release = 1; break;
		case 'c': match_clean = 1; break;
		case 'A': a_first = 1; break;
		case 'N': entry_np = 0; break;
		case 'q': quiet = 1; break;
		default: return 2;
		}
	}
	if (!pid || !alpha || !beta || !r_count || (!entry_count && entry_np)) {
		fprintf(stderr, "usage: pmc_probe --pid P --alpha A --beta B --r-base RB "
				"--r-count RC --entry-base EB --entry-count EC "
				"[--expected-ord N [--release] [--match-clean]] [--a-first] [--no-entry-np] "
				"[--clean-max N] [--max-events N] [--quiet]\n");
		return 2;
	}

	struct sigaction sa = { .sa_handler = on_sig };
	sigemptyset(&sa.sa_mask);
	sa.sa_flags = 0;
	sigaction(SIGINT, &sa, NULL);
	sigaction(SIGTERM, &sa, NULL);

	int fd = npfsm_open(NULL);
	if (fd < 0) { fprintf(stderr, "open /dev/npfsm: %d\n", fd); return 1; }

	struct npfsm_arm arm = {
		.pid = pid, .vcpu_count = 1,
		.r_base_gfn = r_base, .r_count = r_count,
		.watchdog_ms = watchdog_ms, .pmc_enable = 1, .flags = 0,
		.alpha_gfn = alpha, .beta_gfn = beta,
	};
	int rc;
	int tries;
	for (tries = 0; tries < 40; tries++) {
		rc = npfsm_arm(fd, &arm);
		if (rc != -ESRCH)
			break;
		usleep(50000);
	}
	if (rc) { fprintf(stderr, "arm: %d\n", rc); npfsm_close(fd); return 1; }

	struct npfsm_perm np_set[2 + 16];
	uint32_t nE = entry_np ? (entry_count > 16 ? 16 : entry_count) : 0;
	uint32_t nset = 0;
	np_set[nset].gfn = alpha; np_set[nset].mask = NPFSM_PERM_NP; np_set[nset++].__pad = 0;
	np_set[nset].gfn = beta;  np_set[nset].mask = NPFSM_PERM_NP; np_set[nset++].__pad = 0;
	for (uint32_t i = 0; i < nE; i++) {
		np_set[nset].gfn = entry_base + i;
		np_set[nset].mask = NPFSM_PERM_NP;
		np_set[nset++].__pad = 0;
	}
	npfsm_set_perm(fd, np_set, nset);

	printf("[pmc_probe] armed pid=%u A=0x%" PRIx64 " B=0x%" PRIx64
	       " E=[0x%" PRIx64 ",+%u) minimal-NP; waiting for faults...\n",
	       pid, alpha, beta, entry_base, nE);
	fflush(stdout);

	int measuring = 0, hop_clean = 0, matched = 0, prev_was_alpha = 0;
	uint64_t n_events = 0, n_hops = 0, n_clean = 0, n_dirty = 0;
	uint64_t cmin = UINT64_MAX, cmax = 0, csum = 0;
	uint64_t dmin = UINT64_MAX, dmax = 0, dsum = 0;
	uint64_t chist[512] = {0};
	struct timespec t0 = {0}, t1 = {0};
	int have_t0 = 0;

	for (;;) {
		if (g_stop || (max_events && n_events >= max_events))
			break;
		struct npfsm_event ev;
		int r = npfsm_read_event(fd, &ev);
		if (r == 1) break;
		if (r < 0) { if (g_stop) break; continue; }
		if (!have_t0) { clock_gettime(CLOCK_MONOTONIC, &t0); have_t0 = 1; }
		n_events++;

		struct npfsm_cmd cmd = {
			.vcpu_id = ev.vcpu_id, .action = NPFSM_ACT_RESUME,
			.n_perms = nset, .perms = (uint64_t)(uintptr_t)np_set,
		};
		uint64_t g = ev.gfn;
		int do_close = 0, is_e = (g >= entry_base && g < entry_base + nE);
		uint64_t close_pmc = 0;

		if (g == beta) {
			if (!a_first || prev_was_alpha) {
				cmd.pmc_op = NPFSM_PMC_RESET | NPFSM_PMC_START;
				measuring = 1;
				hop_clean = 1;
			} else {
				measuring = 0;
			}
		} else if (g == alpha) {
			if (measuring) {
				close_pmc = ev.pmc_count;
				do_close = 1;
				measuring = 0;
			}
		} else if (is_e) {
			if (measuring)
				hop_clean = 0;
		}
		prev_was_alpha = (g == alpha);

		if (do_close) {
			uint64_t p = close_pmc;
			uint64_t ord = n_hops;
			int clean = (hop_clean && p < clean_max);
			n_hops++;
			if (clean) {
				n_clean++; csum += p;
				if (p < cmin) cmin = p;
				if (p > cmax) cmax = p;
				chist[p < 512 ? p : 511]++;
			} else {
				n_dirty++; dsum += p;
				if (p < dmin) dmin = p;
				if (p > dmax) dmax = p;
			}
			if (!quiet && (n_hops <= 12 || n_hops % 500 == 0))
				printf("  [hop %" PRIu64 "] pmc=%" PRIu64 " %s\n",
				       ord, p, clean ? "CLEAN" : "(irq)");
			int hit = (expected_ord >= 0) &&
				  (match_clean
					? ((int64_t)ord >= expected_ord && clean)
					: ((int64_t)ord == expected_ord));
			if (hit) {
				cmd.action = do_release ? NPFSM_ACT_RESUME
							: NPFSM_ACT_HOLD;
				printf("[pmc_probe] [hit] ord=%" PRIu64 " pmc=%" PRIu64
				       " %s; %s vcpu%u\n", ord, p,
				       clean ? "CLEAN" : "dirty(leaked irq)",
				       do_release ? "resuming" : "HOLDING",
				       ev.vcpu_id);
				matched = 1;
			}
		}
		npfsm_cmd(fd, &cmd);
		if (matched)
			break;
	}
	clock_gettime(CLOCK_MONOTONIC, &t1);
	if (matched && !do_release) {
		printf("[pmc_probe] vCPU HELD at ord=%lld; send SIGINT/SIGTERM to "
		       "release + disarm.\n", (long long)expected_ord);
		fflush(stdout);
		while (!g_stop)
			pause();
	}
	npfsm_disarm(fd);
	npfsm_close(fd);

	double secs = have_t0 ? (t1.tv_sec - t0.tv_sec) +
			       (t1.tv_nsec - t0.tv_nsec) / 1e9 : 0.0;
	printf("\n[pmc_probe] ===== RESULT =====\n");
	printf("events=%" PRIu64 " hops=%" PRIu64 " (clean=%" PRIu64 " dirty=%" PRIu64
	       ") secs=%.3f events/s=%.0f\n",
	       n_events, n_hops, n_clean, n_dirty, secs,
	       secs > 0 ? n_events / secs : 0.0);
	if (n_clean) {
		printf("CLEAN memcmp: min=%" PRIu64 " max=%" PRIu64 " mean=%" PRIu64 "  %s\n",
		       cmin, cmax, csum / n_clean,
		       cmin == cmax ? "<== STABLE: single value" : "(spread)");
		printf("clean-hop EXACT pmc (value:count): ");
		for (int i = 0; i < 512; i++)
			if (chist[i])
				printf("%d:%" PRIu64 " ", i, chist[i]);
		printf("\n");
	}
	if (n_dirty)
		printf("DIRTY hops (memcmp+IRQ handler): min=%" PRIu64 " max=%" PRIu64
		       " mean=%" PRIu64 "\n", dmin, dmax, dsum / n_dirty);
	return 0;
}
