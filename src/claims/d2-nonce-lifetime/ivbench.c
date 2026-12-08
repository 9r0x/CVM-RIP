#include <linux/debugfs.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/random.h>

static unsigned long draws = 2000000;
module_param(draws, ulong, 0444);

static int rate_get(void *data, u64 *val)
{
	u8 iv[12];
	unsigned long i;
	u64 ns = ktime_get_ns();

	for (i = 0; i < draws; i++)
		get_random_bytes(iv, sizeof(iv));
	ns = ktime_get_ns() - ns;
	*val = ns ? draws * 1000000000ULL / ns : 0;
	return 0;
}
DEFINE_DEBUGFS_ATTRIBUTE(rate_fops, rate_get, NULL, "%llu\n");

static struct dentry *dir;

static int __init ivbench_init(void)
{
	dir = debugfs_create_dir("ivbench", NULL);
	debugfs_create_file("rate", 0444, dir, NULL, &rate_fops);
	return 0;
}

static void __exit ivbench_exit(void)
{
	debugfs_remove_recursive(dir);
}

module_init(ivbench_init);
module_exit(ivbench_exit);
MODULE_LICENSE("GPL");
