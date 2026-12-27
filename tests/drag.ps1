# Windows PowerShell -STA. Exercise the real handler with simulated mouse input.
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
$src = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\installer\Install.ps1'))
$cs = [regex]::Match($src, "(?s)glassCs\s*=\s*@'\r?\n(.*?)\r?\n'@").Groups[1].Value
$cs = $cs.Replace('e.ButtonState != MouseButtonState.Pressed', 'false').Replace('Mouse.LeftButton != MouseButtonState.Pressed','false')
$cs = $cs.Replace('win.DragMove();', 'ProbeNativeMove();')
$probe = @"
    public static int Calls;
    public static bool Fail;
    private static void ProbeNativeMove() {
        Calls++;
        EnsureRunning();
        if (!_dragging || _hooked) throw new Exception("Water still rendering during drag");
        if (Fail) throw new InvalidOperationException();
    }
    public static void CheckDrag() {
        var win = new Window();
        var surface = new Grid();
        win.Content = surface;
        EnableDrag(surface);
        var button = new Button();
        var pixel = BitmapSource.Create(4,4,96,96,PixelFormats.Bgra32,null,new byte[64],16);
        var ripple = new LiquidWaterSession(button,new Image(),pixel,pixel,pixel);
        ripple.IsActive = true;
        _sessions.Add(ripple);
        EnsureRunning();
        foreach (var control in new FrameworkElement[] {button, new TextBox(), new ScrollViewer(), new System.Windows.Controls.Primitives.ScrollBar(), new Border()}) {
            surface.Children.Add(control);
            var e = new MouseButtonEventArgs(Mouse.PrimaryDevice,0,MouseButton.Left);
            e.RoutedEvent = Mouse.MouseDownEvent;
            e.Source = control;
            StartDrag(surface,e);
            if (!(control is Border) && Calls != 0) throw new Exception("Interactive control dragged");
            if (control is Border) {
                if (!e.Handled || Calls != 1 || !_hooked || _dragging) throw new Exception("Resume failed");
                Fail = true;
                e.Handled = false;
                StartDrag(surface,e);
                if (Calls != 2 || !_hooked || _dragging) throw new Exception("Cancel recovery failed");
                ripple.IsActive = false;
                StartDrag(surface,e);
                if (Calls != 3 || _hooked || _dragging) throw new Exception("Idle should stay idle");
            }
        }
        Detach(button);
        win.Close();
    }
"@
$cs = $cs.Replace('public static class LiquidWaterManager {', "public static class LiquidWaterManager {" + $probe)
$refs = @('System.Drawing','System.Windows.Forms','PresentationCore','WindowsBase','PresentationFramework','System.Xaml')
Add-Type -ReferencedAssemblies $refs -TypeDefinition $cs
[LiquidWaterManager]::CheckDrag()
'Drag handler passed: controls, pause, resume, cancellation, idle'
