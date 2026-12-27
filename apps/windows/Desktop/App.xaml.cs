using System.Windows;

namespace RevAMPed;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        MainWindow = new MainWindow(new WindowsLaunch(e.Args));
        MainWindow.Show();
    }
}
