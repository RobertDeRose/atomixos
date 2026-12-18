# Export only the AtomixOS disk before RAUC needs a readable boot slot.
# boot_to_ums requests a single export by setting START_UMS in the environment.
{ mmc }: ''
  CONFIG_USE_PREBOOT=y
  CONFIG_PREBOOT="if test x''${START_UMS} = x1; then echo START_UMS=1 requested, entering USB mass storage mode; setenv START_UMS; saveenv; echo Write a new image over the OTG USB cable, then unplug to reboot; ums 0 mmc ${toString mmc}; reset; fi"
''
