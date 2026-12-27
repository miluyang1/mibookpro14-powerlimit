// SPDX-License-Identifier: GPL-2.0-only
/*
 * Xiaomi Book Pro 14 (TM2424) battery charge limit, MIFS WMAA method 1.
 * The main bitland-mifs-wmi driver owns this WMI device. Use the kernel's
 * GUID API to call its battery function without claiming a second binding.
 */
#define pr_fmt(fmt) KBUILD_MODNAME ": " fmt

#include <crypto/sha2.h>
#include <linux/acpi.h>
#include <linux/delay.h>
#include <linux/dmi.h>
#include <linux/hex.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/power_supply.h>
#include <linux/slab.h>
#include <linux/unaligned.h>
#include <acpi/battery.h>

#define MIFS_GUID "B60BFB48-3E5B-49E4-A0E9-8CFFE1B3434B"
#define MIFS_GET 0xfa00
#define MIFS_SET 0xfb00
#define MIFS_BATTERY 0x1000
#define MIFS_LIMIT 2
#define MIFS_SUCCESS 0x8000

static const struct {
	int pct;
	u32 mode;
} limits[] = {
	{ 40, 8 }, { 50, 7 }, { 60, 6 }, { 70, 5 },
	{ 80, 1 }, { 90, 4 }, { 100, 0 },
};

static DEFINE_MUTEX(limit_lock);
static struct acpi_device *wmid;
/* Only BAT0 is supported. ACPI serializes the hook callbacks. */
static bool attached;
static int attach_error;

static int mifs_call(u16 op, u32 mode, u32 *reply)
{
	u8 input[10];
	struct acpi_buffer in = { sizeof(input), input };
	struct acpi_buffer out = { ACPI_ALLOCATE_BUFFER, NULL };
	union acpi_object *obj;
	acpi_status status;
	const u8 *p;
	int ret = -EIO;

	put_unaligned_le16(op, input);
	put_unaligned_le16(MIFS_BATTERY, input + 2);
	put_unaligned_le16(MIFS_LIMIT, input + 4);
	put_unaligned_le32(mode, input + 6);

	status = wmi_evaluate_method(MIFS_GUID, 0, 1, &in, &out);
	obj = out.pointer;
	if (ACPI_FAILURE(status) || !obj || obj->type != ACPI_TYPE_BUFFER ||
	    !obj->buffer.pointer || obj->buffer.length < (reply ? 10 : 2))
		goto done;

	p = obj->buffer.pointer;
	if (get_unaligned_le16(p) != MIFS_SUCCESS)
		goto done;
	if (reply && (get_unaligned_le16(p + 2) != MIFS_BATTERY ||
		      get_unaligned_le16(p + 4) != MIFS_LIMIT))
		goto done;
	if (reply)
		*reply = get_unaligned_le32(p + 6);
	ret = 0;
done:
	kfree(obj);
	return ret;
}

/* Return a verified percentage or a negative errno. */
static int wmi_limit_read(void)
{
	unsigned int i;
	u32 mode;
	int ret;

	ret = mifs_call(MIFS_GET, 0, &mode);
	if (ret)
		return ret;

	for (i = 0; i < ARRAY_SIZE(limits); i++)
		if (limits[i].mode == mode)
			return limits[i].pct;

	return -EPROTO;
}

/*
 * TM2424 AML uses a SystemMemory field, not necessarily the same address
 * space as ec_write(). Pass RefOf(HBDA) to the firmware's own serialized
 * ECWT method, which also takes ECMT. Only WMI may change the enable bit.
 */
static acpi_handle ec, hbda, lonl;
static bool hybrid;
module_param(hybrid, bool, 0444);
MODULE_PARM_DESC(hybrid, "Firmware supports 1 percent steps via ECRD/ECWT");

/* A version change alone need not mean that the verified AML changed.
 * Search by contents: the SSDT instance number can change between boots.
 */
static bool __init table_matches(char *signature, const char *hex)
{
	u8 expected[SHA256_DIGEST_SIZE], digest[SHA256_DIGEST_SIZE];
	struct acpi_table_header *table;
	unsigned int instance;
	bool match;

	if (hex2bin(expected, hex, sizeof(expected)))
		return false;
	for (instance = 1; instance <= 256; instance++) {
		if (ACPI_FAILURE(acpi_get_table(signature, instance, &table)))
			return false;
		sha256((const u8 *)table, table->length, digest);
		match = !memcmp(expected, digest, sizeof(expected));
		acpi_put_table(table);
		if (match)
			return true;
		if (!strcmp(signature, ACPI_SIG_DSDT))
			break;
	}
	return false;
}

static bool __init hybrid_supported(void)
{
	bool known = dmi_match(DMI_BIOS_VERSION, "XMAPT4B0P0B0B");
	bool same_aml;

	if (!dmi_match(DMI_EC_FIRMWARE_RELEASE, "1.11"))
		return false;
	same_aml = table_matches(ACPI_SIG_DSDT,
				 "d956a746211b654ab0ed965ac7a6b2364c9eebd7e2d3271dfc757594859130ff") &&
		   table_matches(ACPI_SIG_SSDT,
				 "b25d27c2f03f1d155d4a821ac76ec47c3015cb230869f24a21efe6a0fb518ad1");
	pr_info("BIOS %s, EC 1.11, reference AML %s\n",
		dmi_get_system_info(DMI_BIOS_VERSION), same_aml ? "matched" : "different");
	if (!known && !same_aml)
		return false;

	return ACPI_SUCCESS(acpi_get_handle(NULL, "\\_SB.PC00.LPCB.Q_EC", &ec)) &&
		ACPI_SUCCESS(acpi_get_handle(ec, "HBDA", &hbda)) &&
		ACPI_SUCCESS(acpi_get_handle(ec, "LONL", &lonl)) &&
		acpi_has_method(ec, "ECRD") && acpi_has_method(ec, "ECWT");
}

static int ec_field_read(acpi_handle field)
{
	union acpi_object arg = {
		.reference = {
			.type = ACPI_TYPE_LOCAL_REFERENCE,
			.actual_type = ACPI_TYPE_FIELD_UNIT,
			.handle = field,
		},
	};
	struct acpi_object_list args = { 1, &arg };
	unsigned long long val;

	if (ACPI_FAILURE(acpi_evaluate_integer(ec, "ECRD", &args, &val)) || val > 255)
		return -EIO;
	return val;
}

static int ec_limit_write(int pct)
{
	union acpi_object input[] = {
		{ .integer = { .type = ACPI_TYPE_INTEGER, .value = pct } },
		{ .reference = { .type = ACPI_TYPE_LOCAL_REFERENCE,
				 .actual_type = ACPI_TYPE_FIELD_UNIT, .handle = hbda } },
	};
	struct acpi_object_list args = { 2, input };

	if (!hybrid || pct < 50 || pct >= 100 || pct % 10 == 0)
		return -EINVAL;
	if (ACPI_FAILURE(acpi_evaluate_object(ec, "ECWT", &args, NULL)))
		return -EIO;
	return 0;
}

static bool valid_limit(int pct)
{
	return pct == 40 || (pct >= 50 && pct <= 100 && (hybrid || pct % 10 == 0));
}

static int limit_read(void)
{
	int flags, pct;

	if (!hybrid)
		return wmi_limit_read();

	/* WMAA GET cannot translate non-preset HBDA values back to mode IDs. */
	flags = ec_field_read(lonl);
	if (flags < 0)
		return flags;
	pct = ec_field_read(hbda);
	if (pct < 0)
		return pct;

	/* Other LONL bits change while charging. ECRD can return 0 on failure. */
	if (!(flags & 1)) {
		if (pct == 100)
			return 100;
		/*
		 * A cold EC may leave HBDA unset or retain the last threshold
		 * with protection off. LONL can legitimately be zero. Require
		 * an independent WMI GET and recheck the enable bit before
		 * reporting a disabled limit. Never infer 100 from zeros alone.
		 */
		if ((!pct || valid_limit(pct)) && wmi_limit_read() == 100) {
			flags = ec_field_read(lonl);
			if (flags >= 0 && !(flags & 1))
				return 100;
		}
		pr_warn_ratelimited("inconsistent EC state: LONL=%d HBDA=%d\n",
				    flags, pct);
		return -EIO;
	}
	if (!valid_limit(pct) || pct == 100)
		return -EPROTO;
	return pct;
}

static int verify_limit(int target)
{
	int i, actual;

	for (i = 0; i < 4; i++) {
		if (i || target % 10)
			msleep(100);
		actual = limit_read();
		if (actual == target)
			return 0;
	}
	pr_warn_ratelimited("requested %d%%, read back %d\n", target, actual);
	return actual < 0 ? actual : -EIO;
}

static int wmi_set_preset(int pct)
{
	unsigned int i;
	int ret;

	for (i = 0; i < ARRAY_SIZE(limits); i++) {
		if (limits[i].pct != pct)
			continue;
		ret = mifs_call(MIFS_SET, limits[i].mode, NULL);
		return ret ? ret : verify_limit(pct);
	}
	return -EINVAL;
}

/* Called with limit_lock held for the complete operation, including rollback. */
static int apply_limit(int pct)
{
	int state, ret;

	if (!valid_limit(pct))
		return -EINVAL;
	if (pct % 10 == 0)
		return wmi_set_preset(pct);

	state = ec_field_read(lonl);
	if (state < 0)
		return state;
	if (!(state & 1)) {
		/* Enable protection via WMI before changing just HBDA. */
		ret = wmi_set_preset(pct / 10 * 10);
		if (ret)
			return ret;
	}
	ret = ec_limit_write(pct);
	return ret ? ret : verify_limit(pct);
}

static int limit_write(int pct)
{
	int previous, ret;

	if (!valid_limit(pct))
		return -EINVAL;
	previous = limit_read();
	if (previous < 0)
		return previous;
	if (pct == previous)
		return 0;

	ret = apply_limit(pct);
	if (ret && limit_read() != previous && apply_limit(previous))
		pr_err_ratelimited("could not restore %d%%; check BAT0\n", previous);
	return ret;
}

static int limit_get_property(struct power_supply *psy,
			      const struct power_supply_ext *ext, void *data,
			      enum power_supply_property prop,
			      union power_supply_propval *val)
{
	int ret;

	if (prop != POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD)
		return -EINVAL;

	mutex_lock(&limit_lock);
	ret = limit_read();
	mutex_unlock(&limit_lock);
	if (ret < 0)
		return ret;

	val->intval = ret;
	return 0;
}

static int limit_set_property(struct power_supply *psy,
			      const struct power_supply_ext *ext, void *data,
			      enum power_supply_property prop,
			      const union power_supply_propval *val)
{
	int ret;

	if (prop != POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD)
		return -EINVAL;

	mutex_lock(&limit_lock);
	ret = limit_write(val->intval);
	mutex_unlock(&limit_lock);
	if (!ret)
		power_supply_changed(psy);

	return ret;
}

static int limit_writeable(struct power_supply *psy,
			   const struct power_supply_ext *ext, void *data,
			   enum power_supply_property prop)
{
	return prop == POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD;
}

static const enum power_supply_property limit_props[] = {
	POWER_SUPPLY_PROP_CHARGE_CONTROL_END_THRESHOLD,
};

static const struct power_supply_ext limit_ext = {
	.name = "xiaomi-charge-wmi",
	.properties = limit_props,
	.num_properties = ARRAY_SIZE(limit_props),
	.get_property = limit_get_property,
	.set_property = limit_set_property,
	.property_is_writeable = limit_writeable,
};

static int add_battery(struct power_supply *psy, struct acpi_battery_hook *hook)
{
	int ret;

	if (strcmp(psy->desc->name, "BAT0"))
		return 0;

	ret = power_supply_register_extension(psy, &limit_ext, &wmid->dev, NULL);
	if (ret) {
		WRITE_ONCE(attach_error, ret);
		dev_err(&psy->dev, "cannot register Xiaomi charge limit: %d\n", ret);
		return ret;
	}
	attached = true;
	return 0;
}

static int remove_battery(struct power_supply *psy, struct acpi_battery_hook *hook)
{
	if (attached && !strcmp(psy->desc->name, "BAT0")) {
		power_supply_unregister_extension(psy, &limit_ext);
		attached = false;
	}
	return 0;
}

static struct acpi_battery_hook limit_hook = {
	.name = "Xiaomi TM2424 charge limit",
	.add_battery = add_battery,
	.remove_battery = remove_battery,
};

static int __init xiaomi_charge_init(void)
{
	acpi_handle handle;
	int pct, err, attempt;

	if (!dmi_match(DMI_SYS_VENDOR, "XIAOMI") ||
	    !dmi_match(DMI_PRODUCT_NAME, "Xiaomi Book Pro 14") ||
	    !dmi_match(DMI_BOARD_NAME, "TM2424") ||
	    wmi_instance_count(MIFS_GUID) != 1)
		return -ENODEV;

	if (ACPI_FAILURE(acpi_get_handle(NULL, "\\_SB.PC00.WMID", &handle)))
		return -ENODEV;
	wmid = acpi_get_acpi_dev(handle);
	if (!wmid)
		return -ENODEV;

	/* Probe with GET only. Never reset the EC on load or resume. */
	hybrid = hybrid_supported();
	if (!hybrid)
		pr_warn("unverified EC interface: WMI presets only, no EC writes\n");
	for (attempt = 0; attempt < 5; attempt++) {
		pct = limit_read();
		if (pct >= 0)
			break;
		msleep(200);
	}
	if (pct < 0) {
		pr_err("firmware GET failed: %d\n", pct);
		acpi_dev_put(wmid);
		return pct;
	}

	battery_hook_register(&limit_hook);
	err = READ_ONCE(attach_error);
	if (err) {
		battery_hook_unregister(&limit_hook);
		acpi_dev_put(wmid);
		return err;
	}
	pr_info("TM2424 charge limit %d%% (%s)\n", pct, hybrid ? "WMI+EC" : "WMI");
	return 0;
}

static void __exit xiaomi_charge_exit(void)
{
	battery_hook_unregister(&limit_hook);
	acpi_dev_put(wmid);
}

module_init(xiaomi_charge_init);
module_exit(xiaomi_charge_exit);

MODULE_DESCRIPTION("Xiaomi Book Pro 14 TM2424 WMI battery charge limit");
MODULE_LICENSE("GPL");
MODULE_VERSION("1.2.1");
