# Platform bindings

Written by `tools/Test-PlatformBindings.ps1` from `modules/PlatformBindings.psd1`; edit the table, not this page.

One row is one capability under one honest name, with the calls that realize it on Windows (as PowerPad imports them), Android and Wayland or Linux. "(new)" marks a Windows call PowerPad does not import yet. Android entries say whether they are NDK exports (`ndk:`), JNIEnv functions (`jni:`) or framework calls through JNI (`java:`).

"(in Subsystem)" marks an Android call that Subsystem's own sources already name: 29 of 81. That is a name search, not proof the call works. These 33 capabilities have no Android call in Subsystem yet: Window.Destroy, Window.Show, Window.Placement, Window.Style, Window.Backdrop, Frame.Request, Display.Scale, Display.Bounds, App.Identity, Events.Post, Pointer.Capture, Pointer.Gesture, Pointer.Shape, Pointer.DoubleTapTime, Locale.Name, Text.Encode, Icon.Load, File.Pick, File.Drop, File.Changed, Uri.Open, Dialog.Message, Print.Document, Settings.Read, Thread.Start, Torch.Set, Haptics.Vibrate, Sensor.Read, Light.Ambient, Notification.Post, Power.Battery, Network.State, Screen.Capture.

## Window

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Window.Create** | `kernel32!GetModuleHandleW`<br>`user32!RegisterClassExW`<br>`user32!CreateWindowExW`<br>`user32!DefWindowProcW` | `ndk:ANativeActivity_onCreate` (in Subsystem)<br>`ndk:ANativeWindow_acquire` | `wl_compositor.create_surface`<br>`xdg_wm_base.get_xdg_surface`<br>`xdg_surface.get_toplevel` |
| **Window.Destroy** | `user32!DestroyWindow`<br>`user32!UnregisterClassW` | `ndk:ANativeActivity_finish`<br>`ndk:ANativeWindow_release` | `xdg_toplevel.destroy`<br>`xdg_surface.destroy`<br>`wl_surface.destroy` |
| **Window.Show** | `user32!ShowWindow`<br>`user32!UpdateWindow`<br>`user32!SetForegroundWindow` | `java:android.app.Activity.startActivity` | `wl_surface.commit`<br>`xdg_activation_v1.activate` |
| **Window.Size** | `user32!GetClientRect` | `ndk:ANativeWindow_getWidth`<br>`ndk:ANativeWindow_getHeight`<br>`java:android.graphics.Canvas.getWidth` (in Subsystem)<br>`java:android.graphics.Canvas.getHeight` (in Subsystem) | `xdg_toplevel.configure`<br>`xdg_surface.configure` |
| **Window.Placement** | `user32!GetWindowRect`<br>`user32!SetWindowPos`<br>`user32!GetWindowPlacement`<br>`user32!SetWindowPlacement`<br>`user32!IsZoomed` | `java:android.view.View.getLocationOnScreen` | `xdg_toplevel.set_maximized`<br>`xdg_toplevel.unset_maximized`<br>`xdg_toplevel.configure` |
| **Window.Style** | `user32!GetWindowLongPtrW`<br>`user32!SetWindowLongPtrW`<br>`user32!GetAncestor`<br>`user32!GetClassNameW`<br>`user32!WindowFromPoint` | `java:android.view.Window.setFlags` | `xdg_toplevel.set_title`<br>`zxdg_decoration_manager_v1.get_toplevel_decoration` |
| **Window.Backdrop** | `dwmapi!DwmSetWindowAttribute`<br>`dwmapi!DwmGetWindowAttribute`<br>`dwmapi!DwmExtendFrameIntoClientArea`<br>`dwmapi!DwmEnableBlurBehindWindow`<br>`user32!SetLayeredWindowAttributes`<br>`user32!GetLayeredWindowAttributes`<br>`user32!UpdateLayeredWindow`<br>`gdi32!CreateRectRgn` | `java:android.view.Window.setBackgroundBlurRadius` | `ext_background_effect_manager_v1.get_background_effect` |
| **Frame.Request** | `user32!ValidateRect`<br>`dwmapi!DwmFlush` (new) | `ndk:AChoreographer_postFrameCallback64` | `wl_surface.frame`<br>`wl_callback.done` |

- **Window.Create:** Android hands the app a window; Windows and Wayland make one. Create names the act on the two that do it.
- **Window.Show:** Wayland shows a surface when its first buffer is committed; there is no separate show call.
- **Window.Size:** Size of the drawable area. Windows calls it the client rect; Wayland tells it in configure events.
- **Window.Placement:** Wayland never tells a client where its window is. Placement means maximized or restored there, and position only on Windows.
- **Window.Backdrop:** Translucency and blur behind the window. Windows calls it Mica, acrylic or layered; backdrop says what the user sees.
- **Frame.Request:** Ask to be told when to draw the next frame. Windows splits it between invalidation and DWM; the other two name the frame.

## Display

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Display.Scale** | `user32!GetDpiForWindow`<br>`user32!SetThreadDpiAwarenessContext` | `ndk:AConfiguration_getDensity` | `wl_output.scale`<br>`wp_fractional_scale_v1.preferred_scale` |
| **Display.Bounds** | `user32!MonitorFromPoint`<br>`user32!MonitorFromRect`<br>`user32!GetMonitorInfoW`<br>`user32!GetSystemMetrics` | `java:android.view.WindowManager.getCurrentWindowMetrics` | `wl_output.geometry`<br>`wl_output.mode`<br>`zxdg_output_v1.logical_size` |

- **Display.Scale:** A scale, not dots per inch: none of the three measures inches.

## Process

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **App.Identity** | `shell32!SetCurrentProcessExplicitAppUserModelID` | `java:android.content.Context.getPackageName` | `xdg_toplevel.set_app_id` |
| **Process.Start** | `kernel32!CreateProcessW`<br>`kernel32!WaitForSingleObject`<br>`kernel32!CloseHandle` | `posix:posix_spawn` (in Subsystem)<br>`posix:waitpid` (in Subsystem) | `posix:posix_spawn` (in Subsystem)<br>`posix:waitpid` (in Subsystem) |
| **Thread.Start** | `kernel32!CreateThread` | `posix:pthread_create` | `posix:pthread_create` |
| **Log.Write** | `kernel32!OutputDebugStringW` (new) | `ndk:__android_log_write` (in Subsystem) | `posix:syslog` |

- **App.Identity:** Android fixes it in the manifest; the others set it at run time.

## Events

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Events.Wait** | `user32!GetMessageW`<br>`user32!PeekMessageW`<br>`user32!MsgWaitForMultipleObjectsEx`<br>`user32!TranslateMessage`<br>`user32!DispatchMessageW` | `ndk:ALooper_pollOnce`<br>`ndk:AInputQueue_getEvent` (in Subsystem)<br>`ndk:AInputQueue_finishEvent` (in Subsystem) | `posix:poll`<br>`wl_display_dispatch`<br>`wl_display_flush` |
| **Events.Post** | `user32!PostMessageW`<br>`user32!SendMessageW`<br>`user32!PostQuitMessage` | `ndk:ALooper_wake`<br>`java:android.app.Activity.runOnUiThread` | `posix:eventfd`<br>`posix:write` |

- **Events.Wait:** One thread waits for the next event and hands it on. A loop, not a message pump: Android and Wayland send no messages.

## Input

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Pointer.Read** | `user32!GetPointerType`<br>`user32!GetMessageExtraInfo`<br>`user32!ClientToScreen`<br>`user32!ScreenToClient` | `ndk:AMotionEvent_getX` (in Subsystem)<br>`ndk:AMotionEvent_getY` (in Subsystem)<br>`ndk:AMotionEvent_getPointerId`<br>`ndk:AMotionEvent_getToolType`<br>`ndk:AMotionEvent_getAction` (in Subsystem) | `wl_pointer.motion`<br>`wl_pointer.button`<br>`wl_touch.down`<br>`wl_touch.motion`<br>`wl_touch.up` |
| **Pointer.Capture** | `user32!SetCapture`<br>`user32!ReleaseCapture` | `java:android.view.View.requestPointerCapture`<br>`java:android.view.View.releasePointerCapture` | `zwp_pointer_constraints_v1.confine_pointer` |
| **Pointer.Gesture** | `user32!SetGestureConfig`<br>`user32!GetGestureInfo`<br>`user32!CloseGestureInfoHandle` | `java:android.view.ScaleGestureDetector.onTouchEvent` | `zwp_pointer_gestures_v1.get_pinch_gesture`<br>`zwp_pointer_gestures_v1.get_swipe_gesture` |
| **Pointer.Shape** | `user32!LoadCursorW`<br>`user32!SetCursor` | `java:android.view.View.setPointerIcon` | `wp_cursor_shape_device_v1.set_shape`<br>`wl_pointer.set_cursor` |
| **Pointer.DoubleTapTime** | `user32!GetDoubleClickTime` | `java:android.view.ViewConfiguration.getDoubleTapTimeout` | `portal:org.freedesktop.portal.Settings.Read` |
| **Keyboard.Modifiers** | `user32!GetKeyState` | `ndk:AKeyEvent_getMetaState` (in Subsystem) | `wl_keyboard.modifiers`<br>`xkb:xkb_state_update_mask` |
| **Keyboard.Key** | `user32!ToUnicode` (new) | `ndk:AKeyEvent_getKeyCode` (in Subsystem)<br>`ndk:AKeyEvent_getAction` (in Subsystem) | `wl_keyboard.key`<br>`xkb:xkb_state_key_get_utf8` |
| **Text.Compose** | `imm32!ImmGetCompositionStringW` (new) | `java:android.view.inputmethod.InputConnection.commitText`<br>`java:android.view.inputmethod.InputMethodManager.showSoftInput` (in Subsystem) | `zwp_text_input_v3.enable`<br>`zwp_text_input_v3.commit_string` |

- **Pointer.Read:** Pointer covers mouse, pen and touch as Windows names it; Android calls each a motion event.
- **Pointer.Capture:** Wayland gives the pressing surface an implicit grab; capture beyond that is a confinement.
- **Pointer.Shape:** Cursor and pointer icon name the same picture; shape is what Wayland asks for.
- **Pointer.DoubleTapTime:** The longest gap between two presses that still count as one double press. Tap or click is the same question.
- **Text.Compose:** Text an input method composes, as opposed to keys. Windows calls it IME composition, Android an input connection.

## Text

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Locale.Name** | `kernel32!GetUserDefaultLocaleName` | `ndk:AConfiguration_getLanguage`<br>`ndk:AConfiguration_getCountry` | `posix:setlocale` |
| **Text.Encode** | `kernel32!GetACP`<br>`kernel32!MultiByteToWideChar`<br>`kernel32!WideCharToMultiByte` | `posix:mbstowcs` | `posix:iconv` |

- **Text.Encode:** Android and Linux are UTF-8 throughout; only Windows needs code pages.

## Graphics

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Draw.Begin** | `d2d1!D2D1CreateFactory`<br>`ole32!CoCreateInstance` | `java:android.view.Surface.lockHardwareCanvas` (in Subsystem)<br>`ndk:ANativeWindow_toSurface` (in Subsystem) | `wl_shm.create_pool`<br>`wl_shm_pool.create_buffer` |
| **Draw.End** | `d2d1!ID2D1RenderTarget::EndDraw` (new) | `java:android.view.Surface.unlockCanvasAndPost` (in Subsystem) | `wl_surface.attach`<br>`wl_surface.damage_buffer`<br>`wl_surface.commit` |
| **Draw.Text** | `dwrite!DWriteCreateFactory`<br>`user32!DrawTextW`<br>`gdi32!CreateFontW`<br>`gdi32!SetTextColor`<br>`gdi32!SetBkMode` | `java:android.graphics.Canvas.drawText` (in Subsystem)<br>`java:android.graphics.Paint.setTypeface` (in Subsystem) | `posix:FT_Load_Glyph` (new) |
| **Draw.Fill** | `user32!FillRect`<br>`gdi32!CreateSolidBrush` | `java:android.graphics.Canvas.drawRect` (in Subsystem)<br>`java:android.graphics.Canvas.drawRoundRect` (in Subsystem) | `posix:pixman_image_fill_rectangles` (new) |
| **Bitmap.Upload** | `user32!GetDC`<br>`user32!ReleaseDC`<br>`gdi32!CreateCompatibleDC`<br>`gdi32!CreateCompatibleBitmap`<br>`gdi32!SelectObject`<br>`gdi32!DeleteObject`<br>`gdi32!DeleteDC` | `java:android.graphics.Bitmap.createBitmap` (in Subsystem)<br>`java:android.graphics.Bitmap.setPixels` (in Subsystem)<br>`ndk:AHardwareBuffer_allocate`<br>`ndk:AHardwareBuffer_lock` | `wl_shm_pool.create_buffer` |
| **Icon.Load** | `user32!LoadIconW`<br>`user32!LoadImageW`<br>`user32!DestroyIcon`<br>`shell32!SHGetStockIconInfo` | `java:android.content.res.Resources.getDrawable` | `portal:org.freedesktop.portal.Settings`<br>`posix:icon-theme lookup` (new) |

- **Draw.Begin:** Windows and Android draw with a system 2D API (Direct2D, Canvas); Wayland only takes buffers, so the app brings its own rasterizer.

## Clipboard

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Clipboard.Read** | `user32!IsClipboardFormatAvailable`<br>`user32!OpenClipboard`<br>`user32!GetClipboardData`<br>`user32!CloseClipboard` | `java:android.content.ClipboardManager.getPrimaryClip` (in Subsystem) | `wl_data_device.selection`<br>`wl_data_offer.receive` |
| **Clipboard.Write** | `user32!OpenClipboard`<br>`user32!EmptyClipboard`<br>`user32!SetClipboardData`<br>`user32!CloseClipboard`<br>`kernel32!GlobalAlloc`<br>`kernel32!GlobalLock`<br>`kernel32!GlobalUnlock`<br>`kernel32!GlobalFree` | `java:android.content.ClipboardManager.setPrimaryClip` (in Subsystem)<br>`java:android.content.ClipData.newPlainText` (in Subsystem) | `wl_data_device_manager.create_data_source`<br>`wl_data_source.offer`<br>`wl_data_device.set_selection` |

## Files

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **File.Pick** | `comdlg32!GetOpenFileNameW`<br>`comdlg32!GetSaveFileNameW`<br>`comdlg32!CommDlgExtendedError` | `java:android.content.Intent.ACTION_OPEN_DOCUMENT`<br>`java:android.content.Intent.ACTION_CREATE_DOCUMENT` | `portal:org.freedesktop.portal.FileChooser.OpenFile`<br>`portal:org.freedesktop.portal.FileChooser.SaveFile` |
| **File.Drop** | `shell32!DragAcceptFiles`<br>`shell32!DragQueryFileW`<br>`shell32!DragFinish` | `java:android.view.View.setOnDragListener`<br>`java:android.view.DragEvent.getClipData` | `wl_data_device.enter`<br>`wl_data_device.drop`<br>`wl_data_offer.receive` |
| **File.Changed** | `shell32!SHChangeNotify` | `java:android.media.MediaScannerConnection.scanFile` | `posix:inotify_add_watch` (new) |

- **File.Pick:** The user picks; the app gets access to what was picked. Android and the portal return a grant, not a path.
- **File.Changed:** Telling the system a file changed. Windows notifies the shell, Android the media scanner.

## Shell

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Uri.Open** | `shell32!ShellExecuteW` | `java:android.content.Intent.ACTION_VIEW`<br>`java:android.app.Activity.startActivity` | `portal:org.freedesktop.portal.OpenURI.OpenURI` |
| **Dialog.Message** | `user32!MessageBoxW` | `java:android.app.AlertDialog.Builder.show` | `portal:none` (new) |
| **Print.Document** | `comdlg32!PrintDlgW`<br>`gdi32!GetDeviceCaps`<br>`gdi32!StartDocW`<br>`gdi32!StartPage`<br>`gdi32!EndPage`<br>`gdi32!EndDoc`<br>`gdi32!AbortDoc` | `java:android.print.PrintManager.print` | `portal:org.freedesktop.portal.Print.Print` |
| **Settings.Read** | `advapi32!RegGetValueW` | `java:android.provider.Settings.System.getInt`<br>`java:android.content.SharedPreferences.getString` | `portal:org.freedesktop.portal.Settings.Read` |

- **Uri.Open:** Open something with whatever the user chose for it. Shell execute describes Windows' mechanism, not the act.
- **Settings.Read:** Settings, not registry: the registry is one of three places Windows keeps them.

## Device

| Capability | Windows | Android | Wayland and Linux |
| --- | --- | --- | --- |
| **Torch.Set** | `winrt:Windows.Devices.Lights.Lamp.IsEnabled` (new) | `java:android.hardware.camera2.CameraManager.setTorchMode` | `posix:/sys/class/leds` (new) |
| **Haptics.Vibrate** | `winrt:Windows.Devices.Haptics.SimpleHapticsController.SendHapticFeedback` (new) | `java:android.os.Vibrator.vibrate` | `posix:/dev/input force feedback` (new) |
| **Sensor.Read** | `winrt:Windows.Devices.Sensors.Accelerometer.GetCurrentReading` (new) | `ndk:ASensorManager_getInstanceForPackage`<br>`ndk:ASensorEventQueue_getEvents` | `posix:iio-sensor-proxy` (new) |
| **Light.Ambient** | `winrt:Windows.Devices.Sensors.LightSensor.GetCurrentReading` (new) | `ndk:ASensorManager_getDefaultSensor` | `posix:iio-sensor-proxy` (new) |
| **Audio.Play** | `mmdevapi!IAudioClient::Initialize` (new) | `ndk:AAudioStreamBuilder_openStream` (in Subsystem)<br>`ndk:AAudioStream_write` (in Subsystem) | `posix:pw_stream_connect` (new) |
| **Notification.Post** | `winrt:Windows.UI.Notifications.ToastNotifier.Show` (new) | `java:android.app.NotificationManager.notify` | `portal:org.freedesktop.portal.Notification.AddNotification` |
| **Power.Battery** | `kernel32!GetSystemPowerStatus` (new) | `java:android.os.BatteryManager.getIntProperty` | `posix:/sys/class/power_supply` (new) |
| **Network.State** | `winrt:Windows.Networking.Connectivity.NetworkInformation.GetInternetConnectionProfile` (new) | `java:android.net.ConnectivityManager.getNetworkCapabilities` | `posix:netlink` (new) |
| **Screen.Capture** | `winrt:Windows.Graphics.Capture.GraphicsCaptureItem` (new) | `java:android.media.projection.MediaProjectionManager.createScreenCaptureIntent`<br>`java:android.media.ImageReader.acquireLatestImage` | `portal:org.freedesktop.portal.ScreenCast.Start` |

- **Audio.Play:** Play a stream of samples. WASAPI, AAudio and PipeWire are each a system's own brand for it.
- **Notification.Post:** Toast is Windows' word for one style of notification; Android uses toast for something else.
- **Screen.Capture:** Every platform asks the user first; the portal and Android both return a stream the user granted.
