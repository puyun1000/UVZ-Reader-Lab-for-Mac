// A one-query, x64 Windows Forms host. Only operates the visible 5.3.2
// bookmark form. No service implementation, session or binary is included.
using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Windows.Forms;

class DirectoryHost {
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    static string kind, number, ticket, input, last;
    static DateTime started, changed;
    static bool sent, done, working;
    static Control output;
    static Form main;

    static IEnumerable<Control> Children(Control root) {
        foreach (Control c in root.Controls) {
            if (!c.Visible) continue;
            yield return c;
            foreach (Control d in Children(c)) yield return d;
        }
    }

    static void Finish(string state, string text) {
        if (done) return;
        done = true;
        string path = @"C:\test\" + ticket;
        File.WriteAllText(path + ".tmp", ticket + "\n" + kind + "\n" + number + "\n" + state + "\n" + text, new UTF8Encoding(false));
        File.Move(path + ".tmp", path + ".txt");
        if (main != null) main.Close();
    }

    static void ReadForm() {
        if ((DateTime.UtcNow-started).TotalSeconds > 45) { Finish("timeout",""); return; }
        foreach (Form f in Application.OpenForms.Cast<Form>().ToArray()) {
            if (!f.Visible) continue;
            if (f.Text == "公告") { f.Close(); return; }
            if (f.Text == "自动解压合成PDF V5.3.2") main = f;
        }
        if (main == null || !main.Visible || !main.Enabled) return;
        if (!sent) {
            var tabs = Children(main).OfType<TabControl>().FirstOrDefault();
            if (tabs == null) return;
            var page = tabs.TabPages.Cast<TabPage>().SingleOrDefault(p => p.Text == "获取书签");
            if (page == null) { Finish("layout",""); return; }
            if (tabs.SelectedTab != page) { tabs.SelectedTab = page; return; }
            var edits = Children(page).OfType<TextBoxBase>().OrderBy(t=>t.Height).ToArray();
            if (edits.Length != 2 || edits[0].Height*3 >= edits[1].Height) { Finish("layout",""); return; }
            var field=edits[0]; output=edits[1];
            var right = field.PointToScreen(new System.Drawing.Point(field.Width,field.Height/2));
            var buttons = Children(page).Where(c=> {
                var p=c.PointToClient(right);
                return c.Enabled && c.Width<field.Width/10 && p.Y>=0 && p.Y<c.Height && p.X>=-15 && p.X<=0;
            }).ToArray();
            if (buttons.Length != 1) {Finish("layout","");return;}
            var button = buttons[0];
            output.Text = "";
            field.Text = input;
            if (field.Text != input || output.Text.Length != 0) {Finish("layout","");return;}
            sent=true;
            var pt=new IntPtr((button.Height/2<<16) + button.Width/2);
            PostMessage(button.Handle,512,IntPtr.Zero,pt);
            PostMessage(button.Handle,513,new IntPtr(1),pt);
            PostMessage(button.Handle,514,IntPtr.Zero,pt);
            return;
        }
        if (!output.Visible || output.IsDisposed) return;
        string s=output.Text;
        if (String.IsNullOrWhiteSpace(s)) { last=null;return; }
        if (last != s) { last=s; changed=DateTime.UtcNow;return; }
        if ((DateTime.UtcNow-changed).TotalMilliseconds < 1000) return;
        if (s.Contains("没有制作书签") && !s.Contains("\t")) {Finish("empty","");return;}
        if (!s.Contains("\t")) return;
        if (s.Length>1000000) {Finish("oversize","");return;}
        Finish("ok",s);
    }

    [STAThread] static int Main(string[] args) {
        if (args.Length!=3) return 2;
        kind=args[0];number=args[1];ticket=args[2];
        if (!Regex.IsMatch(ticket,@"\A[A-F0-9]{32}\z") ||
            !(kind=="SS" && Regex.IsMatch(number,@"\A[0-9]{8}\z") ||
              kind=="DX" && Regex.IsMatch(number,@"\A[0-9]{6,20}\z"))) return 2;
        input=kind=="SS" ? number : "https://book.duxiu.com/bookDetail.jsp?dxNumber="+number;
        Directory.SetCurrentDirectory(AppDomain.CurrentDomain.BaseDirectory);
        started=DateTime.UtcNow;
        using (var timer=new Timer()) {
            timer.Interval=200;
            timer.Tick+=delegate {
                if (done || working) return;
                working=true;
                try { ReadForm(); } catch { Finish("layout",""); }
                finally { working=false; }
            };
            Application.Idle += delegate { if (!timer.Enabled) timer.Start(); };
            try {
                AppDomain.CurrentDomain.ExecuteAssembly(Path.GetFullPath("自动解压合成PDF.exe"),new string[0]);
            } catch {Finish("launch","");}
            if (!done) Finish("closed","");
            return 0;
        }
    }
}
