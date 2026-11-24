using System; using System.Collections.Concurrent;
public static class TestSink {
    public static ConcurrentQueue<string> Lines = new ConcurrentQueue<string>();
    public static ConcurrentQueue<Watchdog.Intent> Intents = new ConcurrentQueue<Watchdog.Intent>();
    public static Action<string> Log = s => Lines.Enqueue(s);
    public static Func<Watchdog.Intent, Watchdog.BridgeEvent, Watchdog.Decision> Classifier(Watchdog.IntentPolicy p) {
        return (i, e) => { Intents.Enqueue(i); return p.Evaluate(i, e.Text, DateTime.Now); };
    }
    // Phase 2 Drive tests: C# delegates for the bridge's pool threads.
    public static Func<System.Collections.Generic.List<Watchdog.PickedFile>, int> DrivePicked(Watchdog.DriveIndex d) { return list => d.AddPicked(list); }
    public static Func<Watchdog.GoogleConfig> Const(Watchdog.GoogleConfig c) { return () => c; }
}