import java.io.File;
import java.util.ArrayList;
import java.util.List;

public final class DetachedProcessLauncher {
    private DetachedProcessLauncher() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length < 5 || !"--".equals(args[3])) {
            throw new IllegalArgumentException("Usage: <workDir> <stdout> <stderr> -- <command> [args...]");
        }

        List<String> command = new ArrayList<String>();
        for (int index = 4; index < args.length; index++) {
            command.add(args[index]);
        }
        if (command.isEmpty()) {
            throw new IllegalArgumentException("Missing child command.");
        }

        ProcessBuilder builder = new ProcessBuilder(command);
        builder.directory(new File(args[0]));
        builder.redirectOutput(new File(args[1]));
        builder.redirectError(new File(args[2]));
        builder.start();
    }
}
