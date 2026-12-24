// Asks for the desktop, which makes Wine start its explorer.exe, and ends.
#include <windows.h>

int main(void)
{
    return GetDesktopWindow() ? 0 : 1;
}
