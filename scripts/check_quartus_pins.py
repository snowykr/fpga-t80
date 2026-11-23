#!/usr/bin/env python3
"""Check a fitted Quartus project against its QSF pin assignments.

    check_quartus_pins.py quartus/de0cv_system.qsf quartus/output_files/de0cv_system.pin

Every top-level port must sit on the pin its QSF location assignment names,
with the I/O standard the QSF gives, and no port may be left for the fitter
to place. Quartus only warns when it ignores an assignment (for example a
node name it cannot parse), so a successful compile does not show this.
"""
import re
import sys


def qsf_assignments(path):
    locations, standards = {}, []
    for line in open(path, encoding="utf-8"):
        line = line.split("#", 1)[0].strip()
        match = re.match(r"set_location_assignment\s+PIN_(\w+)\s+-to\s+(\S+)$", line)
        if match:
            locations[match.group(2)] = match.group(1)
        match = re.match(
            r'set_instance_assignment\s+-name\s+IO_STANDARD\s+"([^"]+)"\s+-to\s+(\S+)$', line)
        if match:
            standards.append((match.group(2), match.group(1)))
    return locations, standards


def standard_for(name, standards):
    for pattern, standard in standards:
        if re.fullmatch(re.escape(pattern).replace(r"\*", r"\d+"), name):
            return standard
    return None


def fitted_pins(path):
    pins = {}
    for line in open(path, encoding="utf-8", errors="replace"):
        fields = [field.strip() for field in line.split(":")]
        # Dedicated pins such as TCK and TDO have a direction but no I/O standard.
        if len(fields) >= 7 and fields[2] in ("input", "output", "bidir") and fields[3]:
            pins[fields[0]] = (fields[1], fields[3], fields[6])
    return pins


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    locations, standards = qsf_assignments(sys.argv[1])
    pins = fitted_pins(sys.argv[2])
    errors = []
    for name, (pin, standard, user_assigned) in sorted(pins.items()):
        if name not in locations:
            errors.append(f"{name}: placed on {pin} with no QSF location assignment")
            continue
        if pin != locations[name] or user_assigned != "Y":
            errors.append(f"{name}: fitted on {pin}, QSF says {locations[name]}")
        wanted = standard_for(name, standards)
        if standard != wanted:
            errors.append(f"{name}: I/O standard {standard!r}, QSF says {wanted!r}")
    for name in sorted(set(locations) - set(pins)):
        errors.append(f"{name}: assigned in the QSF but not a pin of the fitted design")
    if not pins:
        errors.append("no design pins found in the .pin file")
    for error in errors:
        print(f"check_quartus_pins: {error}", file=sys.stderr)
    if errors:
        sys.exit(1)
    print(f"check_quartus_pins: {len(pins)} pins match {sys.argv[1]}")


if __name__ == "__main__":
    main()
