// Hardware fixture for script/check --only playdate-live.
// Build a second copy with -DEDIT_REBUILD to identify the new executable in the log.
#include "pd_api.h"

static unsigned presses;

static int update(void *context) {
    PlaydateAPI *pd = context;
    PDButtons pushed;
    pd->system->getButtonState(NULL, &pushed, NULL);
    if (pushed & kButtonA) {
        ++presses;
        pd->system->logToConsole("EDIT_USB_C A seq=%u", presses);
    }
    if (pushed & kButtonB) {
#if defined(EDIT_WATCHDOG)
        pd->system->logToConsole("EDIT_USB_C watchdog");
        while (1) __asm__ volatile ("nop");
#elif defined(EDIT_CRASH_REPORT)
        pd->system->error("EDIT_USB_C crash fixture");
#else
        pd->system->logToConsole("EDIT_USB_C B");
#endif
    }
    pd->graphics->clear(kColorWhite);
    for (unsigned i = 0; i < 8; ++i) {
        if (presses & (1u << i)) pd->graphics->fillRect(144 + i * 25, 190, 17, 17, kColorBlack);
    }
    return 1;
}

int eventHandler(PlaydateAPI *pd, PDSystemEvent event, uint32_t argument) {
    (void)argument;
    if (event == kEventInit) {
        pd->display->setRefreshRate(50);
        pd->system->setUpdateCallback(update, pd);
#ifdef EDIT_REBUILD
        pd->system->logToConsole("EDIT_USB_C rebuilt hz=50");
#else
        pd->system->logToConsole("EDIT_USB_C start hz=50");
#endif
    }
    return 0;
}
