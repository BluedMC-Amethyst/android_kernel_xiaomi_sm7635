// SPDX-License-Identifier: GPL-2.0
/*
 * BluedMC status node: /sys/kernel/bluedmc/{version,features}
 * (from TechAmethyst's status node, as in the BluedMC HyperOS kernel).
 */
#include <linux/init.h>
#include <linux/kobject.h>
#include <linux/sysfs.h>

#define BLUEDMC_VERSION "BluedMC LOS24 v1.0"
#define BLUEDMC_FEATURES "wlblock tmpfs_xattr ntfs3 cifs net ntsync bbg bbrv3 perf lz4 fqcodel opt autofdo"

static ssize_t version_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sysfs_emit(buf, "%s\n", BLUEDMC_VERSION);
}

static ssize_t features_show(struct kobject *k, struct kobj_attribute *a, char *buf)
{
	return sysfs_emit(buf, "%s\n", BLUEDMC_FEATURES);
}

static struct kobj_attribute bluedmc_version_attr = __ATTR_RO(version);
static struct kobj_attribute bluedmc_features_attr = __ATTR_RO(features);

static struct attribute *bluedmc_attrs[] = {
	&bluedmc_version_attr.attr,
	&bluedmc_features_attr.attr,
	NULL,
};

static const struct attribute_group bluedmc_group = {
	.attrs = bluedmc_attrs,
};

static int __init bluedmc_init(void)
{
	struct kobject *kobj = kobject_create_and_add("bluedmc", kernel_kobj);

	if (!kobj)
		return -ENOMEM;
	return sysfs_create_group(kobj, &bluedmc_group);
}
late_initcall(bluedmc_init);
