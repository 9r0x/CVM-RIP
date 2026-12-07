#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/init.h>
#include <linux/fs.h>
#include <linux/miscdevice.h>
#include <linux/uaccess.h>
#include <linux/slab.h>
#include <linux/wait.h>
#include <linux/sched.h>
#include <linux/poll.h>
#include <linux/spinlock.h>
#include <linux/mutex.h>
#include <linux/jiffies.h>
#include <linux/perf_event.h>
#include <linux/kvm_host.h>
#include <linux/npfsm.h>

#include "npfsm.h"

#define NPFSM_EV_RING		1024
#define NPFSM_R_MAX		(1u << 16)
#define NPFSM_PERMS_MAX		(1u << 16)
#define NPFSM_PMC_RETIRED_INSTR	0xC0
#define NPFSM_PFERR_FETCH	(1ULL << 4)
#define NPFSM_DIAG_LOWMEM	0x80000ULL

static const struct perf_event_attr npfsm_pmc_attr = {
	.type		= PERF_TYPE_RAW,
	.size		= sizeof(struct perf_event_attr),
	.config		= NPFSM_PMC_RETIRED_INSTR,
	.disabled	= 1,
	.pinned		= 1,
	.exclude_host	= 1,
	.exclude_guest	= 0,
};

struct npfsm_vcpu {
	wait_queue_head_t	cmd_wq;
	struct perf_event	*pmc;
	u64			fault_gfn;
	u32			action;
	bool			cmd_ready;
	bool			parked;
	bool			held;
};

static struct npfsm_dev {
	struct mutex		lock;
	spinlock_t		slock;

	bool			armed;
	bool			shutting_down;

	struct kvm		*kvm;
	u64			r_base;
	u32			r_count;
	bool			pmc_enable;
	bool			capture_rip;
	u64			alpha;
	unsigned long		watchdog_j;

	struct npfsm_vcpu	vcpu[NPFSM_MAX_VCPUS];

	struct npfsm_event	ring[NPFSM_EV_RING];
	u32			head, tail;
	u64			seq;
	u64			dropped;
	u64			seen;
	u64			seen_raw;
	u64			lf_min, lf_max;
	u64			lf_cnt;
	u64			lf_first[16];
	u32			lf_n;
	wait_queue_head_t	ev_wq;
} dev;

static inline bool npfsm_in_r(u64 gfn, u64 base, u32 count)
{
	return gfn >= base && (gfn - base) < count;
}

static bool npfsm_ring_empty(void)
{
	return READ_ONCE(dev.head) == READ_ONCE(dev.tail);
}

static void npfsm_ring_push(const struct npfsm_event *ev)
{
	u32 next = (dev.head + 1) % NPFSM_EV_RING;

	if (next == dev.tail) {
		dev.dropped++;
		return;
	}
	dev.ring[dev.head] = *ev;
	WRITE_ONCE(dev.head, next);
}

static bool npfsm_ring_pop(struct npfsm_event *out)
{
	if (npfsm_ring_empty())
		return false;
	*out = dev.ring[dev.tail];
	WRITE_ONCE(dev.tail, (dev.tail + 1) % NPFSM_EV_RING);
	return true;
}


static struct perf_event *npfsm_pmc_get(struct npfsm_vcpu *v)
{
	struct perf_event_attr attr = npfsm_pmc_attr;
	struct perf_event *ev;

	if (v->pmc)
		return v->pmc;
	ev = perf_event_create_kernel_counter(&attr, -1, current, NULL, NULL);
	if (IS_ERR(ev)) {
		pr_warn_ratelimited("npfsm: pmc create failed: %ld\n", PTR_ERR(ev));
		return NULL;
	}
	v->pmc = ev;
	return ev;
}

static u64 npfsm_pmc_read(struct npfsm_vcpu *v)
{
	u64 enabled, running;

	if (!v->pmc)
		return 0;
	return perf_event_read_value(v->pmc, &enabled, &running);
}

static void npfsm_pmc_op(struct npfsm_vcpu *v, u32 op)
{
	if (!v->pmc || !op)
		return;
	if (op & NPFSM_PMC_RESET)
		perf_event_pause(v->pmc, true);
	if (op & NPFSM_PMC_STOP)
		perf_event_disable(v->pmc);
	if (op & NPFSM_PMC_START)
		perf_event_enable(v->pmc);
}

static void npfsm_pmc_free_all(void)
{
	int i;

	for (i = 0; i < NPFSM_MAX_VCPUS; i++) {
		if (dev.vcpu[i].pmc) {
			perf_event_release_kernel(dev.vcpu[i].pmc);
			dev.vcpu[i].pmc = NULL;
		}
	}
}


static int npfsm_apply(bool r_except, u64 keep_gfn,
		       const struct npfsm_perm *perms, u32 n, u64 spare_gfn)
{
	struct npfsm_gfn_perm *batch;
	size_t cap = (r_except ? dev.r_count : 0) + n;
	u32 cnt = 0, i;
	int ret;

	if (!dev.kvm)
		return -ENODEV;
	if (cap == 0)
		return 0;

	batch = kvmalloc_array(cap, sizeof(*batch), GFP_KERNEL);
	if (!batch)
		return -ENOMEM;

	if (r_except) {
		for (i = 0; i < dev.r_count; i++) {
			u64 gfn = dev.r_base + i;

			if (gfn == keep_gfn || gfn == spare_gfn)
				continue;
			batch[cnt].gfn = gfn;
			batch[cnt].mask = NPFSM_PERM_NP;
			batch[cnt].__pad = 0;
			cnt++;
		}
	}
	for (i = 0; i < n; i++) {
		if (perms[i].gfn == spare_gfn || !(perms[i].mask & NPFSM_PERM_NP))
			continue;
		batch[cnt].gfn = perms[i].gfn;
		batch[cnt].mask = NPFSM_PERM_NP;
		batch[cnt].__pad = 0;
		cnt++;
	}

	ret = cnt ? npfsm_set_gfn_perm_range(dev.kvm, batch, cnt) : 0;
	kvfree(batch);
	return ret;
}

static struct npfsm_perm *npfsm_copy_perms(u64 uptr, u32 n)
{
	struct npfsm_perm *p;

	if (!n)
		return NULL;
	if (n > NPFSM_PERMS_MAX || !uptr)
		return ERR_PTR(-EINVAL);
	p = kmalloc_array(n, sizeof(*p), GFP_KERNEL);
	if (!p)
		return ERR_PTR(-ENOMEM);
	if (copy_from_user(p, (void __user *)(uintptr_t)uptr, n * sizeof(*p))) {
		kfree(p);
		return ERR_PTR(-EFAULT);
	}
	return p;
}


static int npfsm_npf_cb(struct kvm_vcpu *vcpu, gpa_t gpa, u64 error_code,
			gpa_t vmsa_gpa)
{
	struct npfsm_vcpu *v;
	struct npfsm_event ev;
	u64 gfn = gpa >> PAGE_SHIFT;
	int idx = vcpu->vcpu_idx;
	u32 action;
	long rc;

	dev.seen_raw++;
	if (dev.seen_raw == 1)
		pr_info("npfsm: first NPF cb armed=%d vcpu->kvm=%p dev.kvm=%p gpa=0x%llx ec=0x%llx\n",
			READ_ONCE(dev.armed), vcpu->kvm, dev.kvm, (u64)gpa, error_code);

	if (!READ_ONCE(dev.armed) || vcpu->kvm != dev.kvm)
		return NPFSM_NPF_CONT;
	dev.seen++;
	if ((error_code & NPFSM_PFERR_FETCH) && gfn < NPFSM_DIAG_LOWMEM) {
		dev.lf_cnt++;
		if (gfn < dev.lf_min)
			dev.lf_min = gfn;
		if (gfn > dev.lf_max)
			dev.lf_max = gfn;
		if (dev.lf_n < ARRAY_SIZE(dev.lf_first))
			dev.lf_first[dev.lf_n++] = gfn;
	}
	if (idx < 0 || idx >= NPFSM_MAX_VCPUS)
		return NPFSM_NPF_CONT;
	if (!npfsm_in_r(gfn, READ_ONCE(dev.r_base), READ_ONCE(dev.r_count)))
		return NPFSM_NPF_CONT;
	if (READ_ONCE(dev.shutting_down))
		return NPFSM_NPF_CONT;

	v = &dev.vcpu[idx];

	ev.gfn = gfn;
	ev.error_code = error_code;
	ev.vmsa_gpa = vmsa_gpa;
	ev.vcpu_id = idx;
	ev.__pad = 0;
	if (READ_ONCE(dev.pmc_enable)) {
		npfsm_pmc_get(v);
		ev.pmc_count = npfsm_pmc_read(v);
	} else {
		ev.pmc_count = 0;
	}

	if (READ_ONCE(dev.capture_rip) && gfn == READ_ONCE(dev.alpha))
		ev.rip = npfsm_capture_rip(vcpu);
	else
		ev.rip = 0;

	spin_lock(&dev.slock);
	ev.seq = ++dev.seq;
	npfsm_ring_push(&ev);
	v->fault_gfn = gfn;
	v->cmd_ready = false;
	v->parked = true;
	spin_unlock(&dev.slock);

	wake_up_interruptible(&dev.ev_wq);

	for (;;) {
		if (v->held)
			rc = wait_event_interruptible(v->cmd_wq,
				READ_ONCE(v->cmd_ready) || READ_ONCE(dev.shutting_down));
		else
			rc = wait_event_interruptible_timeout(v->cmd_wq,
				READ_ONCE(v->cmd_ready) || READ_ONCE(dev.shutting_down),
				dev.watchdog_j);

		if (READ_ONCE(dev.shutting_down))
			break;
		if (!v->held && rc == 0) {
			spin_lock(&dev.slock);
			if (!v->cmd_ready) {
				spin_unlock(&dev.slock);
				pr_warn_ratelimited("npfsm: watchdog resumed vcpu%d @ gfn 0x%llx\n",
						    idx, gfn);
				break;
			}
			spin_unlock(&dev.slock);
		}
		if (rc < 0)
			break;

		spin_lock(&dev.slock);
		if (!v->cmd_ready) {
			spin_unlock(&dev.slock);
			continue;
		}
		action = v->action;
		v->cmd_ready = false;
		spin_unlock(&dev.slock);

		if (action == NPFSM_ACT_HOLD) {
			v->held = true;
			continue;
		}
		v->held = false;
		break;
	}

	spin_lock(&dev.slock);
	v->parked = false;
	v->held = false;
	spin_unlock(&dev.slock);

	return NPFSM_NPF_CONT;
}


static int npfsm_do_arm(struct npfsm_arm *a)
{
	struct kvm *kvm;
	int i;

	if (dev.armed)
		return -EBUSY;
	if (!a->r_count || a->r_count > NPFSM_R_MAX)
		return -EINVAL;
	if (a->vcpu_count > NPFSM_MAX_VCPUS)
		return -EINVAL;

	kvm = npfsm_find_kvm_by_pid(a->pid);
	if (!kvm)
		return -ESRCH;

	for (i = 0; i < NPFSM_MAX_VCPUS; i++) {
		struct npfsm_vcpu *v = &dev.vcpu[i];

		init_waitqueue_head(&v->cmd_wq);
		v->pmc = NULL;
		v->cmd_ready = false;
		v->parked = false;
		v->held = false;
		v->fault_gfn = 0;
	}

	dev.kvm = kvm;
	dev.r_base = a->r_base_gfn;
	dev.r_count = a->r_count;
	dev.pmc_enable = !!a->pmc_enable;
	dev.capture_rip = !!(a->flags & NPFSM_ARM_CAPTURE_RIP);
	dev.alpha = a->alpha_gfn;
	dev.watchdog_j = msecs_to_jiffies(a->watchdog_ms ? a->watchdog_ms : 1000);
	dev.head = dev.tail = 0;
	dev.seq = 0;
	dev.dropped = 0;
	dev.seen = 0;
	dev.seen_raw = 0;
	dev.lf_min = ~0ULL;
	dev.lf_max = 0;
	dev.lf_cnt = 0;
	dev.lf_n = 0;
	dev.shutting_down = false;

	smp_wmb();
	dev.armed = true;

	if (npfsm_npf_register(npfsm_npf_cb)) {
		dev.armed = false;
		dev.kvm = NULL;
		kvm_put_kvm(kvm);
		return -EBUSY;
	}

	pr_info("npfsm: armed pid=%u kvm=%p R=[0x%llx,+0x%x) pmc=%d wd=%ums\n",
		a->pid, kvm, dev.r_base, dev.r_count, dev.pmc_enable,
		jiffies_to_msecs(dev.watchdog_j));
	return 0;
}

static void npfsm_do_disarm(void)
{
	int i;

	if (!dev.armed)
		return;

	WRITE_ONCE(dev.shutting_down, true);
	for (i = 0; i < NPFSM_MAX_VCPUS; i++)
		wake_up_interruptible(&dev.vcpu[i].cmd_wq);
	wake_up_interruptible(&dev.ev_wq);

	npfsm_npf_unregister();

	npfsm_pmc_free_all();

	WRITE_ONCE(dev.armed, false);
	if (dev.kvm) {
		kvm_put_kvm(dev.kvm);
		dev.kvm = NULL;
	}
	pr_info("npfsm: disarmed (cb=%llu seen=%llu in_r=%llu dropped=%llu)\n",
		dev.seen_raw, dev.seen, dev.seq, dev.dropped);
	if (dev.lf_cnt) {
		char buf[16 * 9 + 1];
		int o = 0;
		u32 k;

		for (k = 0; k < dev.lf_n; k++)
			o += scnprintf(buf + o, sizeof(buf) - o, "0x%llx ",
				       dev.lf_first[k]);
		pr_info("npfsm: low-mem(<2G) fetch cnt=%llu gfn=[0x%llx..0x%llx]  armed R=[0x%llx..0x%llx)  first: %s\n",
			dev.lf_cnt, dev.lf_min, dev.lf_max,
			dev.r_base, dev.r_base + dev.r_count, buf);
	} else {
		pr_info("npfsm: NO low-mem(<2G) fetch faults — guest never ran kernel code in low RAM (still in firmware, or .text loaded >2G)\n");
	}
}

static int npfsm_do_set_perm(struct npfsm_perm_batch *b)
{
	struct npfsm_perm *perms;
	int ret;

	if (!dev.armed)
		return -ENODEV;
	perms = npfsm_copy_perms(b->perms, b->n);
	if (IS_ERR(perms))
		return PTR_ERR(perms);

	ret = npfsm_apply(false, 0, perms, b->n, (u64)-1);
	kfree(perms);
	return ret;
}

static int npfsm_do_cmd(struct npfsm_cmd *c)
{
	struct npfsm_vcpu *v;
	struct npfsm_perm *perms = NULL;
	u64 spare;
	int ret;

	if (!dev.armed)
		return -ENODEV;
	if (c->vcpu_id >= NPFSM_MAX_VCPUS)
		return -EINVAL;
	v = &dev.vcpu[c->vcpu_id];

	spin_lock(&dev.slock);
	if (!v->parked) {
		spin_unlock(&dev.slock);
		return -EAGAIN;
	}
	spare = v->fault_gfn;
	spin_unlock(&dev.slock);

	if (c->n_perms) {
		perms = npfsm_copy_perms(c->perms, c->n_perms);
		if (IS_ERR(perms))
			return PTR_ERR(perms);
	}

	ret = npfsm_apply(!!(c->flags & NPFSM_CMD_NP_R_EXCEPT), c->keep_gfn,
			  perms, c->n_perms, spare);
	kfree(perms);
	if (ret < 0)
		return ret;

	npfsm_pmc_op(v, c->pmc_op);

	spin_lock(&dev.slock);
	v->action = c->action;
	v->cmd_ready = true;
	spin_unlock(&dev.slock);
	wake_up_interruptible(&v->cmd_wq);

	return 0;
}

static int npfsm_do_pmc_read(struct npfsm_pmc *p)
{
	if (!dev.armed)
		return -ENODEV;
	if (p->vcpu_id >= NPFSM_MAX_VCPUS)
		return -EINVAL;
	p->count = npfsm_pmc_read(&dev.vcpu[p->vcpu_id]);
	return 0;
}

static long npfsm_ioctl(struct file *f, unsigned int cmd, unsigned long arg)
{
	void __user *uarg = (void __user *)arg;
	int ret;

	mutex_lock(&dev.lock);
	switch (cmd) {
	case NPFSM_IOC_ARM: {
		struct npfsm_arm a;

		ret = copy_from_user(&a, uarg, sizeof(a)) ? -EFAULT : npfsm_do_arm(&a);
		break;
	}
	case NPFSM_IOC_DISARM:
		npfsm_do_disarm();
		ret = 0;
		break;
	case NPFSM_IOC_SET_PERM: {
		struct npfsm_perm_batch b;

		ret = copy_from_user(&b, uarg, sizeof(b)) ? -EFAULT : npfsm_do_set_perm(&b);
		break;
	}
	case NPFSM_IOC_CMD: {
		struct npfsm_cmd c;

		ret = copy_from_user(&c, uarg, sizeof(c)) ? -EFAULT : npfsm_do_cmd(&c);
		break;
	}
	case NPFSM_IOC_PMC_READ: {
		struct npfsm_pmc p;

		if (copy_from_user(&p, uarg, sizeof(p))) {
			ret = -EFAULT;
			break;
		}
		ret = npfsm_do_pmc_read(&p);
		if (!ret && copy_to_user(uarg, &p, sizeof(p)))
			ret = -EFAULT;
		break;
	}
	default:
		ret = -ENOTTY;
	}
	mutex_unlock(&dev.lock);
	return ret;
}

static ssize_t npfsm_read(struct file *f, char __user *buf, size_t len, loff_t *off)
{
	struct npfsm_event ev;
	bool got;

	if (len < sizeof(ev))
		return -EINVAL;

	for (;;) {
		spin_lock(&dev.slock);
		got = npfsm_ring_pop(&ev);
		spin_unlock(&dev.slock);
		if (got)
			break;
		if (f->f_flags & O_NONBLOCK)
			return -EAGAIN;
		if (wait_event_interruptible(dev.ev_wq,
			!npfsm_ring_empty() || READ_ONCE(dev.shutting_down)))
			return -ERESTARTSYS;
		if (READ_ONCE(dev.shutting_down))
			return 0;
	}

	if (copy_to_user(buf, &ev, sizeof(ev)))
		return -EFAULT;
	return sizeof(ev);
}

static __poll_t npfsm_poll(struct file *f, struct poll_table_struct *pt)
{
	__poll_t mask = 0;

	poll_wait(f, &dev.ev_wq, pt);
	spin_lock(&dev.slock);
	if (!npfsm_ring_empty())
		mask |= EPOLLIN | EPOLLRDNORM;
	spin_unlock(&dev.slock);
	return mask;
}

static const struct file_operations npfsm_fops = {
	.owner		= THIS_MODULE,
	.unlocked_ioctl	= npfsm_ioctl,
	.compat_ioctl	= compat_ptr_ioctl,
	.read		= npfsm_read,
	.poll		= npfsm_poll,
	.llseek		= noop_llseek,
};

static struct miscdevice npfsm_misc = {
	.minor		= MISC_DYNAMIC_MINOR,
	.name		= "npfsm",
	.fops		= &npfsm_fops,
	.mode		= 0600,
};

static int __init npfsm_init(void)
{
	mutex_init(&dev.lock);
	spin_lock_init(&dev.slock);
	init_waitqueue_head(&dev.ev_wq);
	return misc_register(&npfsm_misc);
}

static void __exit npfsm_exit(void)
{
	mutex_lock(&dev.lock);
	npfsm_do_disarm();
	mutex_unlock(&dev.lock);
	misc_deregister(&npfsm_misc);
}

module_init(npfsm_init);
module_exit(npfsm_exit);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("NPFSM - SEV-SNP NPF page-execution tracing mechanism");
MODULE_AUTHOR("NPFSM");
