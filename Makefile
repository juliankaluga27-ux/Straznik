TARGET := iphone:clang:10.3:8.0
ARCHS = armv7
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = Straznik
Straznik_FILES = Tweak.x
Straznik_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
Straznik_FRAMEWORKS = UIKit QuartzCore Security CoreLocation AVFoundation CoreMedia AudioToolbox SystemConfiguration

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs app helper
include $(THEOS_MAKE_PATH)/aggregate.mk

# Prawa roota (setuid) pomocnika są już w paczce – działają także wtedy, gdy instalacja przerwie się przed postinst.
before-package::
	$(ECHO_NOTHING)chmod 4755 $(THEOS_STAGING_DIR)/usr/libexec/straznik/szhelper$(ECHO_END)
