# Kbuild for the VPMADT032 firmware loader module, built by akms on the
# user's system. dahdi-fw-get puts Digium's binary object at
# vpmadt032_loader/vpmadt032_<arch>.o_shipped before the build.

ifeq ($(CONFIG_X86_32),y)
  DAHDI_ARCH := x86_32
else
  DAHDI_ARCH := x86_64
endif

obj-m := dahdi_vpmadt032_loader.o
dahdi_vpmadt032_loader-objs := vpmadt032_loader/dahdi_vpmadt032_loader.o \
	vpmadt032_loader/vpmadt032_$(DAHDI_ARCH).o

ccflags-y += -I$(src)/include -I$(src)

# Kbuild does not copy a .o_shipped file any more. Copy it here, and
# write the .cmd file that modpost reads for each object.
$(obj)/vpmadt032_loader/vpmadt032_%.o: $(src)/vpmadt032_loader/vpmadt032_%.o_shipped
	cp $< $@
	echo 'savedcmd_$@ := cp $< $@' > $(@D)/.$(@F).cmd
