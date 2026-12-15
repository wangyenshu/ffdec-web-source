/*
 * ffdec-web launcher: starts the unmodified JPEXS Free Flash Decompiler GUI in the OpenJDK 21
 * WebAssembly runtime and connects it to the web page.
 *
 *  - Sets the result of the charset scan in Utf8Helper from a list computed at build time
 *    (the scan takes about 190 s on an interpreter-only JVM).
 *  - Turns off features that need sockets (update check, debugger server).
 *  - Reads commands from System.in, written by the page (ffdec-web.js):
 *        open <TAB> /path/file.swf    open a file in the GUI; reports "opened" when loading
 *                                     starts and "loaded" when FFDec has loaded it
 *        fit <TAB> width <TAB> height make the main window fill the browser viewport
 *        save                         write the configuration now
 *        selftest                     exercise text shaping and drawing on the main window
 *                                     (used by tools/smoke_test.py; reports "selftest ok")
 *  - Writes events to System.out as lines starting with "@@ffdecweb ", read by the page.
 *
 * GPL-3.0-or-later (same licence as JPEXS Free Flash Decompiler GUI).
 */
package ffdecweb;

import com.jpexs.decompiler.flash.configuration.Configuration;
import com.jpexs.decompiler.flash.gui.Main;
import com.jpexs.decompiler.flash.gui.MainFrame;
import com.jpexs.decompiler.flash.gui.debugger.Debugger;
import com.jpexs.decompiler.flash.gui.debugger.DebuggerTools;
import com.jpexs.helpers.utf8.Utf8Helper;

import java.awt.Color;
import java.awt.EventQueue;
import java.awt.Font;
import java.awt.Frame;
import java.awt.Graphics2D;
import java.awt.RenderingHints;
import java.awt.Toolkit;
import java.awt.Window;
import java.awt.font.FontRenderContext;
import java.awt.font.GlyphVector;
import java.awt.font.TextAttribute;
import java.awt.font.TextLayout;
import java.awt.geom.Ellipse2D;
import java.awt.image.BufferedImage;
import java.io.BufferedReader;
import java.io.File;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.io.PrintStream;
import java.lang.reflect.Field;
import java.nio.charset.Charset;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

public final class WebMain {

    private static final String EVENT = "@@ffdecweb ";
    private static final int SELFTEST_DRAWS = 64;
    private static final PrintStream OUT = System.out;

    private static volatile int fitWidth = -1;
    private static volatile int fitHeight = -1;
    private static volatile boolean announced = false;

    private WebMain() {
    }

    static void event(String s) {
        synchronized (OUT) {
            OUT.println(EVENT + s);
            OUT.flush();
        }
    }

    public static void main(String[] args) throws Exception {
        long t0 = System.currentTimeMillis();
        String home = System.getProperty("user.home");
        new File(home, "files").mkdirs();
        new File(home, "exports").mkdirs();

        injectCharsets();
        disableSocketFeatures();
        tuneConfiguration(home);

        Thread stdin = new Thread(WebMain::readCommands, "ffdecweb-stdin");
        stdin.setDaemon(true);
        stdin.start();

        Thread watcher = new Thread(WebMain::watchMainFrame, "ffdecweb-watch");
        watcher.setDaemon(true);
        watcher.start();

        event("starting " + (System.currentTimeMillis() - t0));
        Main.main(args);
    }

    /** Utf8Helper.getAllowedCharsets() encodes 65536 chars through every charset: minutes on Zero. */
    private static void injectCharsets() {
        try (InputStream in = WebMain.class.getResourceAsStream("charsets.txt")) {
            if (in == null) {
                return;
            }
            String text = new String(in.readAllBytes(), StandardCharsets.UTF_8).trim();
            List<String> list = new ArrayList<>();
            for (String name : text.split(",")) {
                name = name.trim();
                if (!name.isEmpty() && Charset.isSupported(name)) {
                    list.add(name);
                }
            }
            Field f = Utf8Helper.class.getDeclaredField("allowedCharsets");
            f.setAccessible(true);
            f.set(null, list);
        } catch (Throwable t) {
            System.err.println("ffdecweb: charset list not injected: " + t);
        }
    }

    /** The browser has no sockets: keep the debugger server and update check from failing loudly. */
    private static void disableSocketFeatures() {
        try {
            Field f = DebuggerTools.class.getDeclaredField("debugger");
            f.setAccessible(true);
            if (f.get(null) == null) {
                f.set(null, new Debugger(Configuration.debuggerPort.get())); // never started
            }
        } catch (Throwable t) {
            System.err.println("ffdecweb: debugger not disabled: " + t);
        }
        try {
            Configuration.checkForUpdatesAuto.set(false);
        } catch (Throwable t) {
            System.err.println("ffdecweb: update check not disabled: " + t);
        }
    }

    private static void tuneConfiguration(String home) {
        try {
            // FFDec uses English until its own "locale" setting is set (on Windows it reads the
            // installer's choice). Seed it once from the browser language passed by the page.
            String want = System.getProperty("ffdecweb.locale");
            if (want != null && !want.isEmpty() && !Configuration.locale.hasValue()) {
                String match = null;
                for (String code : com.jpexs.decompiler.flash.gui.SelectLanguageDialog.getAvailableLanguages()) {
                    if (code.equalsIgnoreCase(want)) {
                        match = code;
                        break;
                    }
                    if (match == null && code.equalsIgnoreCase(want.split("-")[0])) {
                        match = code;
                    }
                }
                if (match != null) {
                    Configuration.locale.set(match);
                }
            }

            defaultDir(Configuration.lastOpenDir, new File(home, "files"));
            defaultDir(Configuration.lastExportDir, new File(home, "exports"));
            defaultDir(Configuration.lastSaveDir, new File(home, "exports"));
            // files of a previous session are only there if the page kept them
            String session = Configuration.lastSessionFiles.get();
            if (session != null && !session.isEmpty()) {
                StringBuilder kept = new StringBuilder();
                for (String p : session.split(File.pathSeparator, -1)) {
                    if (!p.isEmpty() && new File(p).isFile()) {
                        if (kept.length() > 0) {
                            kept.append(File.pathSeparator);
                        }
                        kept.append(p);
                    }
                }
                Configuration.lastSessionFiles.set(kept.toString());
            }
        } catch (Throwable t) {
            System.err.println("ffdecweb: configuration not tuned: " + t);
        }
    }

    /**
     * Point a "last used directory" setting at a page folder unless the user already picked
     * another existing directory (FFDec's default is ".", the home directory).
     */
    private static void defaultDir(com.jpexs.decompiler.flash.configuration.ConfigurationItem<String> item, File dir) {
        String last = item.get();
        File home = new File(System.getProperty("user.home")).getAbsoluteFile();
        boolean unset = last == null || last.isEmpty() || !new File(last).isDirectory();
        if (!unset) {
            try {
                unset = new File(last).getCanonicalFile().equals(home.getCanonicalFile());
            } catch (java.io.IOException e) {
                unset = true;
            }
        }
        if (unset) {
            item.set(dir.getAbsolutePath());
        }
    }

    private static Window mainWindow() {
        MainFrame mf = Main.getMainFrame();
        return mf == null ? null : mf.getWindow();
    }

    private static void watchMainFrame() {
        while (true) {
            try {
                Thread.sleep(250);
            } catch (InterruptedException e) {
                return;
            }
            Window w = mainWindow();
            if (w != null && w.isShowing()) {
                EventQueue.invokeLater(() -> {
                    fitNow();
                    if (!announced) {
                        announced = true;
                        event("ready");
                    }
                });
                return;
            }
        }
    }

    private static void fitNow() {
        Window w = mainWindow();
        if (w == null || fitWidth <= 0 || fitHeight <= 0) {
            return;
        }
        if (w instanceof Frame) {
            Frame f = (Frame) w;
            if ((f.getExtendedState() & Frame.ICONIFIED) != 0) {
                f.setExtendedState(Frame.NORMAL);
            }
        }
        if (w.getX() != 0 || w.getY() != 0 || w.getWidth() != fitWidth || w.getHeight() != fitHeight) {
            w.setBounds(0, 0, fitWidth, fitHeight);
            w.validate();
        }
    }

    /**
     * Exercise native code paths that behave differently in WebAssembly, a fixed number of times:
     * text shaping through HarfBuzz (SunLayoutEngine), blits from Java memory to the window
     * (XCreateImage, XPutImage) and translucent anti-aliased fills on the window (XGetImage
     * read-back). The page compares malloc'd bytes before and after to detect leaks.
     */
    private static void selfTest() {
        try {
            Font font = new Font(Font.SANS_SERIF, Font.PLAIN, 14);
            FontRenderContext frc = new FontRenderContext(null, true, true);
            char[] text = "office AVA Wa ffi".toCharArray();
            GlyphVector gv = font.layoutGlyphVector(frc, text, 0, text.length, Font.LAYOUT_LEFT_TO_RIGHT);
            Map<TextAttribute, Object> attrs = new HashMap<>();
            attrs.put(TextAttribute.KERNING, TextAttribute.KERNING_ON);
            attrs.put(TextAttribute.LIGATURES, TextAttribute.LIGATURES_ON);
            new TextLayout("office AVA Wa ffi", font.deriveFont(attrs), frc);

            int draws = 0;
            Window w = mainWindow();
            Graphics2D g = w == null ? null : (Graphics2D) w.getGraphics();
            if (g != null) {
                BufferedImage img = new BufferedImage(512, 512, BufferedImage.TYPE_INT_RGB);
                Graphics2D ig = img.createGraphics();
                ig.setColor(Color.LIGHT_GRAY);
                ig.fillRect(0, 0, 512, 512);
                ig.dispose();
                try {
                    for (int i = 0; i < SELFTEST_DRAWS; i++) {
                        g.drawImage(img, 0, 0, null);
                        draws++;
                    }
                    g.setRenderingHint(RenderingHints.KEY_ANTIALIASING, RenderingHints.VALUE_ANTIALIAS_ON);
                    g.setColor(new Color(0x40, 0x80, 0xc0, 0x80));
                    for (int i = 0; i < SELFTEST_DRAWS; i++) {
                        g.fill(new Ellipse2D.Double(16, 16, 400, 400));
                        draws++;
                    }
                    Toolkit.getDefaultToolkit().sync();
                } finally {
                    g.dispose();
                }
                w.repaint();
            }
            event("selftest\tok\t" + gv.getNumGlyphs() + "\t" + draws);
        } catch (Throwable t) {
            event("selftest\tfailed\t" + t);
        }
    }

    private static void readCommands() {
        try (BufferedReader r = new BufferedReader(new InputStreamReader(System.in, StandardCharsets.UTF_8))) {
            String line;
            while ((line = r.readLine()) != null) {
                String[] p = line.split("\t");
                try {
                    switch (p[0]) {
                        case "open": {
                            final String path = p[1];
                            EventQueue.invokeLater(() -> {
                                try {
                                    Object result = Main.openFile(path, null, () -> event("loaded\t" + path), true);
                                    event("opened\t" + path + "\t" + result);
                                } catch (Throwable t) {
                                    event("error\t" + t);
                                }
                            });
                            break;
                        }
                        case "fit":
                            fitWidth = Integer.parseInt(p[1]);
                            fitHeight = Integer.parseInt(p[2]);
                            EventQueue.invokeLater(WebMain::fitNow);
                            break;
                        case "save":
                            Configuration.saveConfig();
                            event("saved");
                            break;
                        case "ping":
                            event("pong");
                            break;
                        case "selftest":
                            EventQueue.invokeLater(WebMain::selfTest);
                            break;
                        default:
                            break;
                    }
                } catch (Throwable t) {
                    event("error\t" + t);
                }
            }
        } catch (Throwable t) {
            System.err.println("ffdecweb: command reader stopped: " + t);
        }
    }
}
