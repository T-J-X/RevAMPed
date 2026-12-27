import org.junit.internal.TextListener;
import org.junit.runner.*;
import org.junit.runner.notification.*;
import java.util.*;

/** Host-only receipt. Case names originate from source, never from runtime messages or payloads. */
public final class CloudTests {
    public static void main(String[] names) throws Exception {
        List<Class<?>> tests = new ArrayList<>();
        for (String name : names) tests.add(Class.forName(name));
        JUnitCore runner = new JUnitCore();
        runner.addListener(new TextListener(System.out));
        Map<String, String> cases = new TreeMap<>();
        runner.addListener(new RunListener() {
            private String label(Description test) {
                String value = test.getClassName() + "." + test.getMethodName();
                return value.matches("dev\\.revamped\\.[A-Za-z0-9_.]+") ? value : "framework";
            }
            @Override public void testStarted(Description d) { cases.put(label(d), "RUNNING"); }
            @Override public void testFailure(Failure f) { cases.put(label(f.getDescription()), "FAIL"); }
            @Override public void testAssumptionFailure(Failure f) { cases.put(label(f.getDescription()), "SKIP"); }
            @Override public void testIgnored(Description d) { cases.put(label(d), "SKIP"); }
            @Override public void testFinished(Description d) { cases.replace(label(d), "RUNNING", "PASS"); }
        });
        Result result = runner.run(tests.toArray(new Class<?>[0]));
        for (Map.Entry<String, String> entry : cases.entrySet()) {
            System.out.println("CASE " + entry.getKey() + " " + entry.getValue());
        }
        System.exit(result.wasSuccessful() ? 0 : 1);
    }
}
