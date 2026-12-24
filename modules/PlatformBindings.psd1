# One capability, its honest name, and the calls that realize it on each
# platform. Windows entries are dll!Function as PowerPad imports them;
# '+' marks a call PowerPad does not import yet. Android entries are
# ndk:<symbol> (an NDK export), jni:<slot> (a JNIEnv function) or
# java:<class>.<method> (a framework call reached through JNI). Wayland
# entries are interface.request or interface.event; Linux entries that are
# not Wayland say where they come from (posix:, portal:, xkb:).
# Where the platforms name one thing three ways, Name takes the most honest
# of them, and Why says what the others hide.
# tools/Test-PlatformBindings.ps1 checks this table against PowerPad.ps1 and
# writes docs/platform-bindings.md from it.
@{
    Schema   = 1
    Bindings = @(
        # ---- Windows and surfaces
        @{ Name = 'Window.Create'; Area = 'Window'
           Windows = 'kernel32!GetModuleHandleW', 'user32!RegisterClassExW', 'user32!CreateWindowExW', 'user32!DefWindowProcW'
           Android = 'ndk:ANativeActivity_onCreate', 'ndk:ANativeWindow_acquire'
           Wayland = 'wl_compositor.create_surface', 'xdg_wm_base.get_xdg_surface', 'xdg_surface.get_toplevel'
           Why = 'Android hands the app a window; Windows and Wayland make one. Create names the act on the two that do it.' }
        @{ Name = 'Window.Destroy'; Area = 'Window'
           Windows = 'user32!DestroyWindow', 'user32!UnregisterClassW'
           Android = 'ndk:ANativeActivity_finish', 'ndk:ANativeWindow_release'
           Wayland = 'xdg_toplevel.destroy', 'xdg_surface.destroy', 'wl_surface.destroy' }
        @{ Name = 'Window.Show'; Area = 'Window'
           Windows = 'user32!ShowWindow', 'user32!UpdateWindow', 'user32!SetForegroundWindow'
           Android = 'java:android.app.Activity.startActivity'
           Wayland = 'wl_surface.commit', 'xdg_activation_v1.activate'
           Why = 'Wayland shows a surface when its first buffer is committed; there is no separate show call.' }
        @{ Name = 'Window.Size'; Area = 'Window'
           Windows = 'user32!GetClientRect'
           Android = 'ndk:ANativeWindow_getWidth', 'ndk:ANativeWindow_getHeight', 'java:android.graphics.Canvas.getWidth', 'java:android.graphics.Canvas.getHeight'
           Wayland = 'xdg_toplevel.configure', 'xdg_surface.configure'
           Why = 'Size of the drawable area. Windows calls it the client rect; Wayland tells it in configure events.' }
        @{ Name = 'Window.Placement'; Area = 'Window'
           Windows = 'user32!GetWindowRect', 'user32!SetWindowPos', 'user32!GetWindowPlacement', 'user32!SetWindowPlacement', 'user32!IsZoomed'
           Android = 'java:android.view.View.getLocationOnScreen'
           Wayland = 'xdg_toplevel.set_maximized', 'xdg_toplevel.unset_maximized', 'xdg_toplevel.configure'
           Why = 'Wayland never tells a client where its window is. Placement means maximized or restored there, and position only on Windows.' }
        @{ Name = 'Window.Style'; Area = 'Window'
           Windows = 'user32!GetWindowLongPtrW', 'user32!SetWindowLongPtrW', 'user32!GetAncestor', 'user32!GetClassNameW', 'user32!WindowFromPoint'
           Android = 'java:android.view.Window.setFlags'
           Wayland = 'xdg_toplevel.set_title', 'zxdg_decoration_manager_v1.get_toplevel_decoration' }
        @{ Name = 'Window.Backdrop'; Area = 'Window'
           Windows = 'dwmapi!DwmSetWindowAttribute', 'dwmapi!DwmGetWindowAttribute', 'dwmapi!DwmExtendFrameIntoClientArea', 'dwmapi!DwmEnableBlurBehindWindow', 'user32!SetLayeredWindowAttributes', 'user32!GetLayeredWindowAttributes', 'user32!UpdateLayeredWindow', 'gdi32!CreateRectRgn'
           Android = 'java:android.view.Window.setBackgroundBlurRadius'
           Wayland = 'ext_background_effect_manager_v1.get_background_effect'
           Why = 'Translucency and blur behind the window. Windows calls it Mica, acrylic or layered; backdrop says what the user sees.' }
        @{ Name = 'Frame.Request'; Area = 'Window'
           Windows = 'user32!ValidateRect', '+dwmapi!DwmFlush'
           Android = 'ndk:AChoreographer_postFrameCallback64'
           Wayland = 'wl_surface.frame', 'wl_callback.done'
           Why = 'Ask to be told when to draw the next frame. Windows splits it between invalidation and DWM; the other two name the frame.' }
        @{ Name = 'Display.Scale'; Area = 'Display'
           Windows = 'user32!GetDpiForWindow', 'user32!SetThreadDpiAwarenessContext'
           Android = 'ndk:AConfiguration_getDensity'
           Wayland = 'wl_output.scale', 'wp_fractional_scale_v1.preferred_scale'
           Why = 'A scale, not dots per inch: none of the three measures inches.' }
        @{ Name = 'Display.Bounds'; Area = 'Display'
           Windows = 'user32!MonitorFromPoint', 'user32!MonitorFromRect', 'user32!GetMonitorInfoW', 'user32!GetSystemMetrics'
           Android = 'java:android.view.WindowManager.getCurrentWindowMetrics'
           Wayland = 'wl_output.geometry', 'wl_output.mode', 'zxdg_output_v1.logical_size' }
        @{ Name = 'App.Identity'; Area = 'Process'
           Windows = 'shell32!SetCurrentProcessExplicitAppUserModelID'
           Android = 'java:android.content.Context.getPackageName'
           Wayland = 'xdg_toplevel.set_app_id'
           Why = 'Android fixes it in the manifest; the others set it at run time.' }
        # ---- Events
        @{ Name = 'Events.Wait'; Area = 'Events'
           Windows = 'user32!GetMessageW', 'user32!PeekMessageW', 'user32!MsgWaitForMultipleObjectsEx', 'user32!TranslateMessage', 'user32!DispatchMessageW'
           Android = 'ndk:ALooper_pollOnce', 'ndk:AInputQueue_getEvent', 'ndk:AInputQueue_finishEvent'
           Wayland = 'posix:poll', 'wl_display_dispatch', 'wl_display_flush'
           Why = 'One thread waits for the next event and hands it on. A loop, not a message pump: Android and Wayland send no messages.' }
        @{ Name = 'Events.Post'; Area = 'Events'
           Windows = 'user32!PostMessageW', 'user32!SendMessageW', 'user32!PostQuitMessage'
           Android = 'ndk:ALooper_wake', 'java:android.app.Activity.runOnUiThread'
           Wayland = 'posix:eventfd', 'posix:write' }
        # ---- Input
        @{ Name = 'Pointer.Read'; Area = 'Input'
           Windows = 'user32!GetPointerType', 'user32!GetMessageExtraInfo', 'user32!ClientToScreen', 'user32!ScreenToClient'
           Android = 'ndk:AMotionEvent_getX', 'ndk:AMotionEvent_getY', 'ndk:AMotionEvent_getPointerId', 'ndk:AMotionEvent_getToolType', 'ndk:AMotionEvent_getAction'
           Wayland = 'wl_pointer.motion', 'wl_pointer.button', 'wl_touch.down', 'wl_touch.motion', 'wl_touch.up'
           Why = 'Pointer covers mouse, pen and touch as Windows names it; Android calls each a motion event.' }
        @{ Name = 'Pointer.Capture'; Area = 'Input'
           Windows = 'user32!SetCapture', 'user32!ReleaseCapture'
           Android = 'java:android.view.View.requestPointerCapture', 'java:android.view.View.releasePointerCapture'
           Wayland = 'zwp_pointer_constraints_v1.confine_pointer'
           Why = 'Wayland gives the pressing surface an implicit grab; capture beyond that is a confinement.' }
        @{ Name = 'Pointer.Gesture'; Area = 'Input'
           Windows = 'user32!SetGestureConfig', 'user32!GetGestureInfo', 'user32!CloseGestureInfoHandle'
           Android = 'java:android.view.ScaleGestureDetector.onTouchEvent'
           Wayland = 'zwp_pointer_gestures_v1.get_pinch_gesture', 'zwp_pointer_gestures_v1.get_swipe_gesture' }
        @{ Name = 'Pointer.Shape'; Area = 'Input'
           Windows = 'user32!LoadCursorW', 'user32!SetCursor'
           Android = 'java:android.view.View.setPointerIcon'
           Wayland = 'wp_cursor_shape_device_v1.set_shape', 'wl_pointer.set_cursor'
           Why = 'Cursor and pointer icon name the same picture; shape is what Wayland asks for.' }
        @{ Name = 'Pointer.DoubleTapTime'; Area = 'Input'
           Windows = 'user32!GetDoubleClickTime'
           Android = 'java:android.view.ViewConfiguration.getDoubleTapTimeout'
           Wayland = 'portal:org.freedesktop.portal.Settings.Read'
           Why = 'The longest gap between two presses that still count as one double press. Tap or click is the same question.' }
        @{ Name = 'Keyboard.Modifiers'; Area = 'Input'
           Windows = 'user32!GetKeyState'
           Android = 'ndk:AKeyEvent_getMetaState'
           Wayland = 'wl_keyboard.modifiers', 'xkb:xkb_state_update_mask' }
        @{ Name = 'Keyboard.Key'; Area = 'Input'
           Windows = '+user32!ToUnicode'
           Android = 'ndk:AKeyEvent_getKeyCode', 'ndk:AKeyEvent_getAction'
           Wayland = 'wl_keyboard.key', 'xkb:xkb_state_key_get_utf8' }
        @{ Name = 'Text.Compose'; Area = 'Input'
           Windows = '+imm32!ImmGetCompositionStringW'
           Android = 'java:android.view.inputmethod.InputConnection.commitText', 'java:android.view.inputmethod.InputMethodManager.showSoftInput'
           Wayland = 'zwp_text_input_v3.enable', 'zwp_text_input_v3.commit_string'
           Why = 'Text an input method composes, as opposed to keys. Windows calls it IME composition, Android an input connection.' }
        # ---- Text and locale
        @{ Name = 'Locale.Name'; Area = 'Text'
           Windows = 'kernel32!GetUserDefaultLocaleName'
           Android = 'ndk:AConfiguration_getLanguage', 'ndk:AConfiguration_getCountry'
           Wayland = 'posix:setlocale' }
        @{ Name = 'Text.Encode'; Area = 'Text'
           Windows = 'kernel32!GetACP', 'kernel32!MultiByteToWideChar', 'kernel32!WideCharToMultiByte'
           Android = 'posix:mbstowcs'
           Wayland = 'posix:iconv'
           Why = 'Android and Linux are UTF-8 throughout; only Windows needs code pages.' }
        # ---- Drawing
        @{ Name = 'Draw.Begin'; Area = 'Graphics'
           Windows = 'd2d1!D2D1CreateFactory', 'ole32!CoCreateInstance'
           Android = 'java:android.view.Surface.lockHardwareCanvas', 'ndk:ANativeWindow_toSurface'
           Wayland = 'wl_shm.create_pool', 'wl_shm_pool.create_buffer'
           Why = 'Windows and Android draw with a system 2D API (Direct2D, Canvas); Wayland only takes buffers, so the app brings its own rasterizer.' }
        @{ Name = 'Draw.End'; Area = 'Graphics'
           Windows = '+d2d1!ID2D1RenderTarget::EndDraw'
           Android = 'java:android.view.Surface.unlockCanvasAndPost'
           Wayland = 'wl_surface.attach', 'wl_surface.damage_buffer', 'wl_surface.commit' }
        @{ Name = 'Draw.Text'; Area = 'Graphics'
           Windows = 'dwrite!DWriteCreateFactory', 'user32!DrawTextW', 'gdi32!CreateFontW', 'gdi32!SetTextColor', 'gdi32!SetBkMode'
           Android = 'java:android.graphics.Canvas.drawText', 'java:android.graphics.Paint.setTypeface'
           Wayland = '+posix:FT_Load_Glyph' }
        @{ Name = 'Draw.Fill'; Area = 'Graphics'
           Windows = 'user32!FillRect', 'gdi32!CreateSolidBrush'
           Android = 'java:android.graphics.Canvas.drawRect', 'java:android.graphics.Canvas.drawRoundRect'
           Wayland = '+posix:pixman_image_fill_rectangles' }
        @{ Name = 'Bitmap.Upload'; Area = 'Graphics'
           Windows = 'user32!GetDC', 'user32!ReleaseDC', 'gdi32!CreateCompatibleDC', 'gdi32!CreateCompatibleBitmap', 'gdi32!SelectObject', 'gdi32!DeleteObject', 'gdi32!DeleteDC'
           Android = 'java:android.graphics.Bitmap.createBitmap', 'java:android.graphics.Bitmap.setPixels', 'ndk:AHardwareBuffer_allocate', 'ndk:AHardwareBuffer_lock'
           Wayland = 'wl_shm_pool.create_buffer' }
        @{ Name = 'Icon.Load'; Area = 'Graphics'
           Windows = 'user32!LoadIconW', 'user32!LoadImageW', 'user32!DestroyIcon', 'shell32!SHGetStockIconInfo'
           Android = 'java:android.content.res.Resources.getDrawable'
           Wayland = 'portal:org.freedesktop.portal.Settings', '+posix:icon-theme lookup' }
        # ---- Clipboard, files and the shell
        @{ Name = 'Clipboard.Read'; Area = 'Clipboard'
           Windows = 'user32!IsClipboardFormatAvailable', 'user32!OpenClipboard', 'user32!GetClipboardData', 'user32!CloseClipboard'
           Android = 'java:android.content.ClipboardManager.getPrimaryClip'
           Wayland = 'wl_data_device.selection', 'wl_data_offer.receive' }
        @{ Name = 'Clipboard.Write'; Area = 'Clipboard'
           Windows = 'user32!OpenClipboard', 'user32!EmptyClipboard', 'user32!SetClipboardData', 'user32!CloseClipboard', 'kernel32!GlobalAlloc', 'kernel32!GlobalLock', 'kernel32!GlobalUnlock', 'kernel32!GlobalFree'
           Android = 'java:android.content.ClipboardManager.setPrimaryClip', 'java:android.content.ClipData.newPlainText'
           Wayland = 'wl_data_device_manager.create_data_source', 'wl_data_source.offer', 'wl_data_device.set_selection' }
        @{ Name = 'File.Pick'; Area = 'Files'
           Windows = 'comdlg32!GetOpenFileNameW', 'comdlg32!GetSaveFileNameW', 'comdlg32!CommDlgExtendedError'
           Android = 'java:android.content.Intent.ACTION_OPEN_DOCUMENT', 'java:android.content.Intent.ACTION_CREATE_DOCUMENT'
           Wayland = 'portal:org.freedesktop.portal.FileChooser.OpenFile', 'portal:org.freedesktop.portal.FileChooser.SaveFile'
           Why = 'The user picks; the app gets access to what was picked. Android and the portal return a grant, not a path.' }
        @{ Name = 'File.Drop'; Area = 'Files'
           Windows = 'shell32!DragAcceptFiles', 'shell32!DragQueryFileW', 'shell32!DragFinish'
           Android = 'java:android.view.View.setOnDragListener', 'java:android.view.DragEvent.getClipData'
           Wayland = 'wl_data_device.enter', 'wl_data_device.drop', 'wl_data_offer.receive' }
        @{ Name = 'File.Changed'; Area = 'Files'
           Windows = 'shell32!SHChangeNotify'
           Android = 'java:android.media.MediaScannerConnection.scanFile'
           Wayland = '+posix:inotify_add_watch'
           Why = 'Telling the system a file changed. Windows notifies the shell, Android the media scanner.' }
        @{ Name = 'Uri.Open'; Area = 'Shell'
           Windows = 'shell32!ShellExecuteW'
           Android = 'java:android.content.Intent.ACTION_VIEW', 'java:android.app.Activity.startActivity'
           Wayland = 'portal:org.freedesktop.portal.OpenURI.OpenURI'
           Why = 'Open something with whatever the user chose for it. Shell execute describes Windows'' mechanism, not the act.' }
        @{ Name = 'Dialog.Message'; Area = 'Shell'
           Windows = 'user32!MessageBoxW'
           Android = 'java:android.app.AlertDialog.Builder.show'
           Wayland = '+portal:none' }
        @{ Name = 'Print.Document'; Area = 'Shell'
           Windows = 'comdlg32!PrintDlgW', 'gdi32!GetDeviceCaps', 'gdi32!StartDocW', 'gdi32!StartPage', 'gdi32!EndPage', 'gdi32!EndDoc', 'gdi32!AbortDoc'
           Android = 'java:android.print.PrintManager.print'
           Wayland = 'portal:org.freedesktop.portal.Print.Print' }
        @{ Name = 'Settings.Read'; Area = 'Shell'
           Windows = 'advapi32!RegGetValueW'
           Android = 'java:android.provider.Settings.System.getInt', 'java:android.content.SharedPreferences.getString'
           Wayland = 'portal:org.freedesktop.portal.Settings.Read'
           Why = 'Settings, not registry: the registry is one of three places Windows keeps them.' }
        # ---- Processes and threads
        @{ Name = 'Process.Start'; Area = 'Process'
           Windows = 'kernel32!CreateProcessW', 'kernel32!WaitForSingleObject', 'kernel32!CloseHandle'
           Android = 'posix:posix_spawn', 'posix:waitpid'
           Wayland = 'posix:posix_spawn', 'posix:waitpid' }
        @{ Name = 'Thread.Start'; Area = 'Process'
           Windows = 'kernel32!CreateThread'
           Android = 'posix:pthread_create'
           Wayland = 'posix:pthread_create' }
        @{ Name = 'Log.Write'; Area = 'Process'
           Windows = '+kernel32!OutputDebugStringW'
           Android = 'ndk:__android_log_write'
           Wayland = 'posix:syslog' }
        # ---- Devices (Subsystem-Research \Device\Android\*)
        @{ Name = 'Torch.Set'; Area = 'Device'
           Windows = '+winrt:Windows.Devices.Lights.Lamp.IsEnabled'
           Android = 'java:android.hardware.camera2.CameraManager.setTorchMode'
           Wayland = '+posix:/sys/class/leds' }
        @{ Name = 'Haptics.Vibrate'; Area = 'Device'
           Windows = '+winrt:Windows.Devices.Haptics.SimpleHapticsController.SendHapticFeedback'
           Android = 'java:android.os.Vibrator.vibrate'
           Wayland = '+posix:/dev/input force feedback' }
        @{ Name = 'Sensor.Read'; Area = 'Device'
           Windows = '+winrt:Windows.Devices.Sensors.Accelerometer.GetCurrentReading'
           Android = 'ndk:ASensorManager_getInstanceForPackage', 'ndk:ASensorEventQueue_getEvents'
           Wayland = '+posix:iio-sensor-proxy' }
        @{ Name = 'Light.Ambient'; Area = 'Device'
           Windows = '+winrt:Windows.Devices.Sensors.LightSensor.GetCurrentReading'
           Android = 'ndk:ASensorManager_getDefaultSensor'
           Wayland = '+posix:iio-sensor-proxy' }
        @{ Name = 'Audio.Play'; Area = 'Device'
           Windows = '+mmdevapi!IAudioClient::Initialize'
           Android = 'ndk:AAudioStreamBuilder_openStream', 'ndk:AAudioStream_write'
           Wayland = '+posix:pw_stream_connect'
           Why = 'Play a stream of samples. WASAPI, AAudio and PipeWire are each a system''s own brand for it.' }
        @{ Name = 'Notification.Post'; Area = 'Device'
           Windows = '+winrt:Windows.UI.Notifications.ToastNotifier.Show'
           Android = 'java:android.app.NotificationManager.notify'
           Wayland = 'portal:org.freedesktop.portal.Notification.AddNotification'
           Why = 'Toast is Windows'' word for one style of notification; Android uses toast for something else.' }
        @{ Name = 'Power.Battery'; Area = 'Device'
           Windows = '+kernel32!GetSystemPowerStatus'
           Android = 'java:android.os.BatteryManager.getIntProperty'
           Wayland = '+posix:/sys/class/power_supply' }
        @{ Name = 'Network.State'; Area = 'Device'
           Windows = '+winrt:Windows.Networking.Connectivity.NetworkInformation.GetInternetConnectionProfile'
           Android = 'java:android.net.ConnectivityManager.getNetworkCapabilities'
           Wayland = '+posix:netlink' }
        @{ Name = 'Screen.Capture'; Area = 'Device'
           Windows = '+winrt:Windows.Graphics.Capture.GraphicsCaptureItem'
           Android = 'java:android.media.projection.MediaProjectionManager.createScreenCaptureIntent', 'java:android.media.ImageReader.acquireLatestImage'
           Wayland = 'portal:org.freedesktop.portal.ScreenCast.Start'
           Why = 'Every platform asks the user first; the portal and Android both return a stream the user granted.' }
    )
}
