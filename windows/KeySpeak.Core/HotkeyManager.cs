using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;

namespace KeySpeak.Core;

public sealed class HotkeyManager : IDisposable
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100;
    private const int WM_KEYUP = 0x0101;
    private const int WM_SYSKEYDOWN = 0x0104;
    private const int WM_SYSKEYUP = 0x0105;
    private const int WM_QUIT = 0x0012;
    private const uint LLKHF_INJECTED = 0x10;

    private const ushort VK_LSHIFT = 0xA0;
    private const ushort VK_RSHIFT = 0xA1;
    private const ushort VK_LCONTROL = 0xA2;
    private const ushort VK_RCONTROL = 0xA3;
    private const ushort VK_LMENU = 0xA4;
    private const ushort VK_RMENU = 0xA5;
    private const ushort VK_LWIN = 0x5B;
    private const ushort VK_RWIN = 0x5C;
    private const ushort VK_ESCAPE = 0x1B;
    private const ushort VK_SPACE = 0x20;

    private readonly object _stateLock = new();
    private HotkeyBinding _binding;
    private HotkeyMode _mode;
    private double _holdLockDuration;

    private SynchronizationContext? _callbackContext;
    private Thread? _hookThread;
    private uint _hookThreadId;
    private IntPtr _hookHandle = IntPtr.Zero;
    private HookProc? _hookDelegate;
    private ManualResetEventSlim? _startedEvent;
    private ManualResetEventSlim? _stoppedEvent;
    private Timer? _watchdogTimer;

    private bool _isModifierKeyHeld;
    private bool _isRegularKeyHeld;
    private bool _observedPhysicalKeyDownOnPress;
    private bool _isHandsFreeLocked;
    private bool _suppressNextReleaseStop;
    private long _longPressGeneration;
    private CancellationTokenSource? _pendingHoldCts;
    private long _lastLeftControlDownTick;

    private Action<HotkeyBinding>? _captureCompletion;
    private ushort? _pendingCaptureModifierVk;
    private bool _captureUsedOtherKey;

    public HotkeyBinding Binding
    {
        get { lock (_stateLock) return _binding; }
        set
        {
            lock (_stateLock)
            {
                _binding = value;
                ResetHeldStateLocked();
            }
        }
    }

    public HotkeyMode Mode
    {
        get { lock (_stateLock) return _mode; }
        set
        {
            lock (_stateLock)
            {
                _mode = value;
                ResetHeldStateLocked();
            }
        }
    }

    public double HoldLockDuration
    {
        get { lock (_stateLock) return _holdLockDuration; }
        set { lock (_stateLock) _holdLockDuration = value; }
    }

    public event Action? OnPressStart;
    public event Action? OnReleaseStop;
    public event Action? OnHoldLocked;
    public event Action? OnToggle;
    public event Action? OnCaptureCancelled;
    public Func<bool>? IsSessionActive { get; set; }

    public HotkeyManager(HotkeyBinding binding, HotkeyMode mode, double holdLockDuration = 1.5)
    {
        _binding = binding;
        _mode = mode;
        _holdLockDuration = holdLockDuration;
    }

    public bool Start()
    {
        Stop();
        _callbackContext = SynchronizationContext.Current;

        var started = new ManualResetEventSlim(false);
        var stopped = new ManualResetEventSlim(false);
        var didStart = false;

        var thread = new Thread(() =>
        {
            _hookThreadId = GetCurrentThreadId();
            _hookDelegate = HookCallback;
            using var module = Process.GetCurrentProcess().MainModule;
            var hMod = module is not null ? GetModuleHandle(module.ModuleName) : IntPtr.Zero;
            var hook = SetWindowsHookEx(WH_KEYBOARD_LL, _hookDelegate, hMod, 0);

            if (hook == IntPtr.Zero)
            {
                didStart = false;
                started.Set();
                stopped.Set();
                return;
            }

            lock (_stateLock)
            {
                _hookHandle = hook;
            }

            didStart = true;
            started.Set();

            while (GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0)
            {
                TranslateMessage(ref msg);
                DispatchMessage(ref msg);
            }

            UnhookWindowsHookEx(hook);
            lock (_stateLock)
            {
                _hookHandle = IntPtr.Zero;
                _hookThreadId = 0;
                _hookDelegate = null;
                InvalidateWatchdogLocked();
            }
            stopped.Set();
        })
        {
            Name = "KeySpeak.HotkeyHook",
            IsBackground = true,
            Priority = ThreadPriority.Highest
        };

        lock (_stateLock)
        {
            _hookThread = thread;
            _startedEvent = started;
            _stoppedEvent = stopped;
        }

        thread.Start();
        started.Wait(TimeSpan.FromSeconds(2));
        started.Dispose();

        if (!didStart)
        {
            lock (_stateLock)
            {
                _hookThread = null;
                _stoppedEvent?.Dispose();
                _stoppedEvent = null;
            }
        }

        return didStart;
    }

    public void Stop()
    {
        uint threadId;
        Thread? thread;
        ManualResetEventSlim? stopped;

        lock (_stateLock)
        {
            ResetHeldStateLocked();
            threadId = _hookThreadId;
            thread = _hookThread;
            stopped = _stoppedEvent;
            _hookThread = null;
            _stoppedEvent = null;
        }

        if (threadId != 0)
        {
            PostThreadMessage(threadId, WM_QUIT, UIntPtr.Zero, IntPtr.Zero);
        }

        if (thread is not null && !ReferenceEquals(thread, Thread.CurrentThread) && stopped is not null)
        {
            stopped.Wait(TimeSpan.FromSeconds(1));
        }
        stopped?.Dispose();
    }

    public void StartCapturingHotkey(Action<HotkeyBinding> completion)
    {
        lock (_stateLock)
        {
            ResetHeldStateLocked();
            _captureCompletion = completion;
            _pendingCaptureModifierVk = null;
            _captureUsedOtherKey = false;
        }
    }

    public void CancelCapturingHotkey()
    {
        lock (_stateLock)
        {
            _captureCompletion = null;
            _pendingCaptureModifierVk = null;
            _captureUsedOtherKey = false;
        }
        PostToCallbackContext(() => OnCaptureCancelled?.Invoke());
    }

    private IntPtr HookCallback(int nCode, IntPtr wParam, IntPtr lParam)
    {
        if (nCode < 0)
        {
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        var info = Marshal.PtrToStructure<KBDLLHOOKSTRUCT>(lParam);
        if ((info.flags & LLKHF_INJECTED) != 0)
        {
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        var msg = wParam.ToInt32();
        var isKeyDown = msg == WM_KEYDOWN || msg == WM_SYSKEYDOWN;
        var isKeyUp = msg == WM_KEYUP || msg == WM_SYSKEYUP;
        if (!isKeyDown && !isKeyUp)
        {
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        var vk = (ushort)info.vkCode;

        // Track AltGr synthetic LCtrl emitted immediately before RAlt on European keyboards
        if (vk == VK_LCONTROL && isKeyDown)
        {
            _lastLeftControlDownTick = Environment.TickCount64;
        }

        bool isCapturing;
        lock (_stateLock)
        {
            isCapturing = _captureCompletion is not null;
        }

        if (isCapturing)
        {
            if (HandleCaptureEvent(vk, isKeyDown, isKeyUp))
            {
                return (IntPtr)1;
            }
            return CallNextHookEx(_hookHandle, nCode, wParam, lParam);
        }

        var swallow = ProcessKeyEvent(vk, isKeyDown, isKeyUp, CurrentModifierFlags());
        return swallow ? (IntPtr)1 : CallNextHookEx(_hookHandle, nCode, wParam, lParam);
    }

    private bool HandleCaptureEvent(ushort vk, bool isKeyDown, bool isKeyUp)
    {
        if (IsModifierVirtualKey(vk))
        {
            if (isKeyDown)
            {
                lock (_stateLock)
                {
                    _pendingCaptureModifierVk = vk;
                    _captureUsedOtherKey = false;
                }
            }
            else if (isKeyUp)
            {
                Action<HotkeyBinding>? completion = null;
                HotkeyBinding? captured = null;
                lock (_stateLock)
                {
                    if (_pendingCaptureModifierVk == vk && !_captureUsedOtherKey)
                    {
                        captured = new HotkeyBinding(
                            vk,
                            0,
                            true,
                            DescribeShortcut(vk, 0, true)
                        );
                        completion = _captureCompletion;
                        _captureCompletion = null;
                        _pendingCaptureModifierVk = null;
                    }
                }
                if (captured is not null && completion is not null)
                {
                    PostToCallbackContext(() => completion(captured));
                }
            }
            return false;
        }

        if (isKeyDown)
        {
            var mods = CurrentModifierFlags();
            if (vk == VK_ESCAPE && mods == 0)
            {
                CancelCapturingHotkey();
                return true;
            }

            Action<HotkeyBinding>? completion;
            HotkeyBinding newBinding;
            lock (_stateLock)
            {
                _captureUsedOtherKey = true;
                _pendingCaptureModifierVk = null;
                completion = _captureCompletion;
                _captureCompletion = null;
                newBinding = new HotkeyBinding(
                    vk,
                    mods,
                    false,
                    DescribeShortcut(vk, mods, false)
                );
            }

            if (completion is not null)
            {
                PostToCallbackContext(() => completion(newBinding));
            }
            return true;
        }

        return false;
    }

    /// <summary>
    /// Core hotkey state machine (exposed internally for unit testing without live OS hooks).
    /// Returns true if the event should be swallowed.
    /// </summary>
    internal bool ProcessKeyEvent(ushort vk, bool isKeyDown, bool isKeyUp, ulong activeModifiers)
    {
        var action = KeyAction.None;

        lock (_stateLock)
        {
            if (_binding.IsModifierOnly)
            {
                if (isKeyDown && _isModifierKeyHeld && vk != _binding.KeyCode)
                {
                    // Cancel lock timer if user is typing a modifier+key shortcut (ignore AltGr LCtrl)
                    var isAltGrPair = _binding.KeyCode == VK_RMENU && vk == VK_LCONTROL;
                    if (!isAltGrPair)
                    {
                        CancelPendingLongPressLocked();
                    }
                    return false;
                }

                if (vk != _binding.KeyCode)
                {
                    return false;
                }

                if (isKeyDown && !_isModifierKeyHeld)
                {
                    _isModifierKeyHeld = true;
                    _observedPhysicalKeyDownOnPress = IsVirtualKeyDown(vk);
                    StartWatchdogLocked();
                    action = KeyAction.Pressed;
                }
                else if (isKeyUp && _isModifierKeyHeld)
                {
                    _isModifierKeyHeld = false;
                    _observedPhysicalKeyDownOnPress = false;
                    InvalidateWatchdogLocked();
                    action = KeyAction.Released;
                }
            }
            else
            {
                if (isKeyDown && vk == _binding.KeyCode && activeModifiers == _binding.ModifierFlags)
                {
                    if (!_isRegularKeyHeld)
                    {
                        _isRegularKeyHeld = true;
                        _observedPhysicalKeyDownOnPress = IsVirtualKeyDown(vk);
                        StartWatchdogLocked();
                        action = KeyAction.PressedAndSwallow;
                    }
                    else
                    {
                        return true;
                    }
                }
                else if (isKeyUp && vk == _binding.KeyCode && _isRegularKeyHeld)
                {
                    _isRegularKeyHeld = false;
                    _observedPhysicalKeyDownOnPress = false;
                    InvalidateWatchdogLocked();
                    action = KeyAction.ReleasedAndSwallow;
                }
            }
        }

        switch (action)
        {
            case KeyAction.Pressed:
                HandleHotkeyPressed();
                return false;
            case KeyAction.Released:
                HandleHotkeyReleased();
                return false;
            case KeyAction.PressedAndSwallow:
                HandleHotkeyPressed();
                return true;
            case KeyAction.ReleasedAndSwallow:
                HandleHotkeyReleased();
                return true;
            default:
                return false;
        }
    }

    private void HandleHotkeyPressed()
    {
        HotkeyMode mode;
        double delaySec;
        lock (_stateLock)
        {
            mode = _mode;
            delaySec = Math.Max(0.2, _holdLockDuration);
        }

        switch (mode)
        {
            case HotkeyMode.HoldToTalk:
                PostToCallbackContext(() => OnPressStart?.Invoke());
                break;

            case HotkeyMode.ToggleToTalk:
                PostToCallbackContext(() => OnToggle?.Invoke());
                break;

            case HotkeyMode.LongPressToToggle:
                long targetGen;
                lock (_stateLock)
                {
                    CancelPendingLongPressLocked();
                    targetGen = _longPressGeneration;
                }

                PostToCallbackContext(() =>
                {
                    if (IsSessionActive?.Invoke() == true)
                    {
                        lock (_stateLock)
                        {
                            CancelPendingLongPressLocked();
                            _isHandsFreeLocked = false;
                            _suppressNextReleaseStop = true;
                        }
                        OnReleaseStop?.Invoke();
                        return;
                    }

                    CancellationTokenSource cts;
                    lock (_stateLock)
                    {
                        _isHandsFreeLocked = false;
                        _suppressNextReleaseStop = false;
                        if (_mode != HotkeyMode.LongPressToToggle ||
                            _longPressGeneration != targetGen ||
                            (!_isModifierKeyHeld && !_isRegularKeyHeld))
                        {
                            return;
                        }
                        cts = new CancellationTokenSource();
                        _pendingHoldCts = cts;
                    }

                    OnPressStart?.Invoke();

                    var token = cts.Token;
                    _ = Task.Delay(TimeSpan.FromSeconds(delaySec), token).ContinueWith(_ =>
                    {
                        if (token.IsCancellationRequested) return;
                        PostToCallbackContext(() =>
                        {
                            if (IsSessionActive?.Invoke() != true) return;
                            bool locked;
                            lock (_stateLock)
                            {
                                if (_mode != HotkeyMode.LongPressToToggle ||
                                    _longPressGeneration != targetGen ||
                                    (!_isModifierKeyHeld && !_isRegularKeyHeld))
                                {
                                    return;
                                }
                                _isHandsFreeLocked = true;
                                locked = true;
                            }
                            if (locked)
                            {
                                OnHoldLocked?.Invoke();
                            }
                        });
                    }, CancellationToken.None, TaskContinuationOptions.ExecuteSynchronously, TaskScheduler.Default);
                });
                break;
        }
    }

    private void HandleHotkeyReleased()
    {
        bool shouldStop;
        lock (_stateLock)
        {
            CancelPendingLongPressLocked();
            if (_suppressNextReleaseStop)
            {
                _suppressNextReleaseStop = false;
                shouldStop = false;
            }
            else
            {
                shouldStop = _mode switch
                {
                    HotkeyMode.HoldToTalk => true,
                    HotkeyMode.LongPressToToggle => !_isHandsFreeLocked,
                    HotkeyMode.ToggleToTalk => false,
                    _ => false
                };
            }
        }

        if (shouldStop)
        {
            PostToCallbackContext(() => OnReleaseStop?.Invoke());
        }
    }

    private void VerifyHeldKeyStillDown()
    {
        bool released = false;
        lock (_stateLock)
        {
            if (!_observedPhysicalKeyDownOnPress)
            {
                return;
            }

            if (_isModifierKeyHeld && _binding.IsModifierOnly)
            {
                if (!IsVirtualKeyDown(_binding.KeyCode))
                {
                    _isModifierKeyHeld = false;
                    _observedPhysicalKeyDownOnPress = false;
                    InvalidateWatchdogLocked();
                    released = true;
                }
            }
            else if (_isRegularKeyHeld && !_binding.IsModifierOnly)
            {
                if (!IsVirtualKeyDown(_binding.KeyCode))
                {
                    _isRegularKeyHeld = false;
                    _observedPhysicalKeyDownOnPress = false;
                    InvalidateWatchdogLocked();
                    released = true;
                }
            }
            else
            {
                InvalidateWatchdogLocked();
            }
        }

        if (released)
        {
            HandleHotkeyReleased();
        }
    }

    private void StartWatchdogLocked()
    {
        _watchdogTimer ??= new Timer(_ => VerifyHeldKeyStillDown(), null, 100, 100);
    }

    private void InvalidateWatchdogLocked()
    {
        _watchdogTimer?.Dispose();
        _watchdogTimer = null;
    }

    private void ResetHeldStateLocked()
    {
        CancelPendingLongPressLocked();
        _isModifierKeyHeld = false;
        _isRegularKeyHeld = false;
        _observedPhysicalKeyDownOnPress = false;
        _isHandsFreeLocked = false;
        _suppressNextReleaseStop = false;
        InvalidateWatchdogLocked();
    }

    private void CancelPendingLongPressLocked()
    {
        _longPressGeneration++;
        try { _pendingHoldCts?.Cancel(); } catch { }
        _pendingHoldCts?.Dispose();
        _pendingHoldCts = null;
    }

    private void PostToCallbackContext(Action action)
    {
        if (_callbackContext is not null)
        {
            _callbackContext.Post(_ => action(), null);
        }
        else
        {
            action();
        }
    }

    private static bool IsVirtualKeyDown(ushort vk)
        => (GetAsyncKeyState(vk) & 0x8000) != 0;

    private ulong CurrentModifierFlags()
    {
        ulong mask = 0;
        if (IsVirtualKeyDown(VK_LSHIFT) || IsVirtualKeyDown(VK_RSHIFT)) mask |= HotkeyBinding.ModifierShift;
        if ((IsVirtualKeyDown(VK_LCONTROL) && Environment.TickCount64 - _lastLeftControlDownTick > 25) || IsVirtualKeyDown(VK_RCONTROL))
            mask |= HotkeyBinding.ModifierControl;
        if (IsVirtualKeyDown(VK_LMENU) || IsVirtualKeyDown(VK_RMENU)) mask |= HotkeyBinding.ModifierAlt;
        if (IsVirtualKeyDown(VK_LWIN) || IsVirtualKeyDown(VK_RWIN)) mask |= HotkeyBinding.ModifierWin;
        return mask;
    }

    public static bool IsModifierVirtualKey(ushort vk) => vk is
        VK_LSHIFT or VK_RSHIFT or
        VK_LCONTROL or VK_RCONTROL or
        VK_LMENU or VK_RMENU or
        VK_LWIN or VK_RWIN;

    public static string DescribeShortcut(ushort keyCode, ulong modifierFlags, bool isModifierOnly)
    {
        if (isModifierOnly)
        {
            return keyCode switch
            {
                VK_RMENU => "Right Alt",
                VK_LMENU => "Left Alt",
                VK_RCONTROL => "Right Ctrl",
                VK_LCONTROL => "Left Ctrl",
                VK_RSHIFT => "Right Shift",
                VK_LSHIFT => "Left Shift",
                VK_RWIN => "Right Win",
                VK_LWIN => "Left Win",
                _ => $"Modifier ({keyCode})"
            };
        }

        var parts = new List<string>();
        if ((modifierFlags & HotkeyBinding.ModifierControl) != 0) parts.Add("Ctrl");
        if ((modifierFlags & HotkeyBinding.ModifierAlt) != 0) parts.Add("Alt");
        if ((modifierFlags & HotkeyBinding.ModifierShift) != 0) parts.Add("Shift");
        if ((modifierFlags & HotkeyBinding.ModifierWin) != 0) parts.Add("Win");
        parts.Add(KeyName(keyCode));
        return string.Join(" + ", parts);
    }

    public static string KeyName(ushort keyCode) => keyCode switch
    {
        >= 0x41 and <= 0x5A => ((char)keyCode).ToString(),
        >= 0x30 and <= 0x39 => ((char)keyCode).ToString(),
        >= 0x70 and <= 0x7E => $"F{keyCode - 0x70 + 1}",
        VK_SPACE => "Space",
        0x0D => "Enter",
        0x09 => "Tab",
        0x08 => "Backspace",
        VK_ESCAPE => "Escape",
        0x25 => "Left",
        0x26 => "Up",
        0x27 => "Right",
        0x28 => "Down",
        _ => $"Key 0x{keyCode:X2}"
    };

    public void Dispose()
    {
        Stop();
    }

    private enum KeyAction
    {
        None,
        Pressed,
        Released,
        PressedAndSwallow,
        ReleasedAndSwallow
    }

    private delegate IntPtr HookProc(int nCode, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    private struct KBDLLHOOKSTRUCT
    {
        public uint vkCode;
        public uint scanCode;
        public uint flags;
        public uint time;
        public UIntPtr dwExtraInfo;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct MSG
    {
        public IntPtr hwnd;
        public uint message;
        public UIntPtr wParam;
        public IntPtr lParam;
        public uint time;
        public int ptX;
        public int ptY;
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int idHook, HookProc lpfn, IntPtr hMod, uint dwThreadId);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hhk);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hhk, int nCode, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern int GetMessage(out MSG lpMsg, IntPtr hWnd, uint wMsgFilterMin, uint wMsgFilterMax);

    [DllImport("user32.dll")]
    private static extern bool TranslateMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern IntPtr DispatchMessage(ref MSG lpMsg);

    [DllImport("user32.dll")]
    private static extern bool PostThreadMessage(uint idThread, uint Msg, UIntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int vKey);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string? lpModuleName);

    [DllImport("kernel32.dll")]
    private static extern uint GetCurrentThreadId();
}
