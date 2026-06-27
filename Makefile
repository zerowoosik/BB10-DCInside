.PHONY: all debug release clean qmake

all: debug

debug:
	$(MAKE) -C arm debug

release:
	$(MAKE) -C arm release

clean:
	$(MAKE) -C arm clean

qmake:
	$(QMAKE) -spec $(QNX_TARGET)/usr/share/qt4/mkspecs/blackberry-armv7le-qcc CONFIG+=debug_and_release CONFIG+=device -o arm/Makefile DCInside.pro
