using System; using System.Collections.Concurrent;
public static class TestSink {
    public static ConcurrentQueue<string> Lines = new ConcurrentQueue<string>();
    public static ConcurrentQueue<Watchdog.Intent> Intents = new ConcurrentQueue<Watchdog.Intent>();
    public static Action<string> Log = s => Lines.Enqueue(s);
    public static Func<Watchdog.Intent, Watchdog.BridgeEvent, Watchdog.Decision> Classifier(Watchdog.IntentPolicy p) {
        return (i, e) => { Intents.Enqueue(i); return p.Evaluate(i, e.Text, DateTime.Now); };
    }
    public class Flag { public volatile bool Value; public Func<bool> Get; }
    public static Flag Switch(bool v) { var f = new Flag { Value = v }; f.Get = () => f.Value; return f; }
}