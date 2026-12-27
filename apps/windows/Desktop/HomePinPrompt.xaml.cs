using System.Security;
using System.Windows;
using System.Windows.Controls;

namespace RevAMPed;

public partial class HomePinPrompt : UserControl
{
    public HomePinPrompt() => InitializeComponent();

    internal SecureString? Ask(Window dialog, string name)
    {
        Member.Text = "Unlock " + name;
        SecureString? submitted = null;
        Entry.PasswordChanged += (_, _) =>
        {
            using var candidate = Entry.SecurePassword;
            Confirm.IsEnabled = HomePin.Valid(candidate);
        };
        dialog.Loaded += (_, _) => Entry.Focus();
        dialog.Deactivated += (_, _) => Entry.Clear();
        dialog.Closed += (_, _) => Entry.Clear();
        Confirm.Click += (_, _) =>
        {
            if (!Confirm.IsEnabled || !dialog.IsActive) return;
            submitted = Entry.SecurePassword;
            submitted.MakeReadOnly();
            Entry.Clear();
            dialog.DialogResult = true;
        };
        try
        {
            if (dialog.ShowDialog() != true) return null;
            var oneUse = submitted;
            submitted = null;
            return oneUse;
        }
        finally
        {
            Entry.Clear();
            submitted?.Dispose();
        }
    }
}
