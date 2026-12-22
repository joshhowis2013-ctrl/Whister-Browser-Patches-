using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Reflection;
using System.Net.Http;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text.Json;
using System.Threading;
using Microsoft.Win32;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace WhisterAnimatedInstaller;

public partial class MainWindow : Window
{
    private const long TemporarySpaceAllowanceBytes = 32L * 1024 * 1024;
    private const string DiagnosticsApiUrl = "https://security-api.whisterbrowser.com/api/diagnostics";
    private static readonly HttpClient DiagnosticsClient = new() { Timeout = TimeSpan.FromSeconds(5) };
    private const string UpdateManifestUrl =
        "https://beta-updates.whisterbrowser.com/win/beta/manifest.json";
    private readonly DispatcherTimer _progressTimer = new() { Interval = TimeSpan.FromMilliseconds(120) };
    private readonly Stopwatch _installClock = new();
    private readonly int _payloadFileCount;
    private readonly long _payloadSizeBytes;
    private readonly long _backendSizeBytes;
    private string? _installLogPath;
    private string _lastLogContent = string.Empty;
    private string _lastDisplayedLog = string.Empty;
    private readonly object _commandOutputLock = new();
    private readonly StringBuilder _commandOutput = new();
    private bool _detailedMode;
    private bool _isInstalling;
    private bool IsOnlineInstaller =>
        string.Equals(ReadAssemblyMetadata("WhisterOnlineInstaller"), "true",
            StringComparison.OrdinalIgnoreCase);

    public MainWindow()
    {
        InitializeComponent();
        _payloadFileCount = int.TryParse(ReadAssemblyMetadata("WhisterPayloadFileCount"), out var fileCount)
            ? fileCount
            : 0;
        _payloadSizeBytes = ReadAssemblyMetadataBytes("WhisterPayloadSizeBytes");
        _backendSizeBytes = ReadAssemblyMetadataBytes("WhisterBackendSizeBytes");
        InstallPathBox.Text = GetRegisteredInstallDirectory() ??
            Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Programs", "Whister");
        MinimalDiagnosticsBox.IsChecked = ReadDiagnosticsConsent();
        UpdateSpaceAvailability();
        var badgePulse = new DoubleAnimation(1, 1.06, TimeSpan.FromSeconds(1.8))
        {
            AutoReverse = true,
            RepeatBehavior = RepeatBehavior.Forever,
            EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
        };
        WelcomeBadgeScale.BeginAnimation(ScaleTransform.ScaleXProperty, badgePulse);
        WelcomeBadgeScale.BeginAnimation(
            ScaleTransform.ScaleYProperty,
            new DoubleAnimation(1, 1.06, TimeSpan.FromSeconds(1.8))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            });
        VersionText.Text = $"EXPERIMENTAL SETUP  ·  {Assembly.GetExecutingAssembly().GetName().Version?.ToString(3)}";
        _progressTimer.Tick += AnimateProgress;
        Loaded += (_, _) => ShowPage(WelcomePage);
        Closing += (_, e) => e.Cancel = _isInstalling;
    }

    private static void PreserveInstallLog(string logPath)
    {
        if (!File.Exists(logPath))
        {
            return;
        }

        try
        {
            var logDirectory = Path.Combine(
                Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                "Whister", "InstallerLogs");
            Directory.CreateDirectory(logDirectory);
            var destination = Path.Combine(
                logDirectory, $"install-{DateTime.Now:yyyyMMdd-HHmmss}.log");
            File.Copy(logPath, destination, overwrite: true);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not preserve the Whister install log: {0}", ex.Message);
        }
    }

    private void AppendCommandOutput(string? line)
    {
        if (!string.IsNullOrWhiteSpace(line))
        {
            lock (_commandOutputLock)
            {
                _commandOutput.AppendLine(line);
            }
            AppendInstallLog($"[installer] {line}");
        }
    }

    private void AppendInstallLog(string line)
    {
        if (string.IsNullOrWhiteSpace(_installLogPath))
        {
            return;
        }

        try
        {
            File.AppendAllText(
                _installLogPath,
                $"[{DateTimeOffset.Now:O}] {line}{Environment.NewLine}",
                Encoding.UTF8);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not write the Whister install log: {0}", ex.Message);
        }
    }

    private static string CreateInstallLogPath()
    {
        var logDirectory = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Whister", "InstallerLogs");
        Directory.CreateDirectory(logDirectory);
        return Path.Combine(
            logDirectory, $"install-{DateTime.Now:yyyyMMdd-HHmmss}-{Guid.NewGuid():N}.log");
    }

    private string GetCommandOutput()
    {
        lock (_commandOutputLock)
        {
            return _commandOutput.ToString();
        }
    }

    private static string? ReadAssemblyMetadata(string key) =>
        Assembly.GetExecutingAssembly()
            .GetCustomAttributes<AssemblyMetadataAttribute>()
            .FirstOrDefault(attribute => attribute.Key == key)
            ?.Value;

    private static long ReadAssemblyMetadataBytes(string key) =>
        long.TryParse(
            ReadAssemblyMetadata(key),
            NumberStyles.None,
            CultureInfo.InvariantCulture,
            out var bytes) && bytes > 0
            ? bytes
            : 0;

    private static string FormatBytes(long bytes)
    {
        const double bytesPerMiB = 1024d * 1024d;
        const double bytesPerGiB = bytesPerMiB * 1024d;
        return bytes >= bytesPerGiB
            ? $"{bytes / bytesPerGiB:0.##} GiB"
            : $"{bytes / bytesPerMiB:0.#} MiB";
    }

    private static long GetSetupFileSizeBytes()
    {
        var executablePath = Environment.ProcessPath;
        if (string.IsNullOrWhiteSpace(executablePath))
        {
            return 0;
        }

        try
        {
            return new FileInfo(executablePath).Length;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not read the setup file size: {0}", ex.Message);
            return 0;
        }
    }

    private static string? GetRegisteredInstallDirectory()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Whister");
        var value = key?.GetValue("InstallDir") as string;
        return string.IsNullOrWhiteSpace(value) ? null : value;
    }

    private void InstallPathBox_TextChanged(object sender, TextChangedEventArgs e)
    {
        ValidationMessage.Visibility = Visibility.Collapsed;
        UpdateSpaceAvailability();
    }

    private void UpdateSpaceAvailability()
    {
        if (_payloadSizeBytes <= 0 || _backendSizeBytes <= 0)
        {
            SpaceRequirementText.Text =
                "Space requirements are unavailable in this setup package. Rebuild the package before installing.";
            SpaceAvailabilityText.Text = "Installation is disabled because its space requirement could not be verified.";
            SpaceAvailabilityText.Foreground =
                new SolidColorBrush(System.Windows.Media.Color.FromRgb(255, 155, 155));
            InstallSpaceText.Text = SpaceRequirementText.Text;
            InstallButton.IsEnabled = false;
            return;
        }

        var temporaryRequiredBytes = checked(_backendSizeBytes + TemporarySpaceAllowanceBytes);
        var setupFileSizeBytes = GetSetupFileSizeBytes();
        SpaceRequirementText.Text =
            $"Installed browser files: {FormatBytes(_payloadSizeBytes)} on the selected drive.\n" +
            $"Temporary setup files: {FormatBytes(temporaryRequiredBytes)} on the Windows temp drive " +
            $"(includes {FormatBytes(TemporarySpaceAllowanceBytes)} working room).\n" +
            $"Downloaded setup file: {(setupFileSizeBytes > 0 ? FormatBytes(setupFileSizeBytes) : "size unavailable")} " +
            "(already stored separately).";
        InstallSpaceText.Text =
            $"Estimated use: {FormatBytes(_payloadSizeBytes)} installed, plus " +
            $"{FormatBytes(temporaryRequiredBytes)} temporary space.";

        if (!TryGetInstallDirectory(out var installDirectory, out var pathError))
        {
            SpaceAvailabilityText.Text = pathError;
            SpaceAvailabilityText.Foreground =
                new SolidColorBrush(System.Windows.Media.Color.FromRgb(167, 179, 197));
            InstallButton.IsEnabled = false;
            return;
        }

        var hasEnoughSpace = TryCheckAvailableSpace(
            installDirectory, out var availability, out _);
        SpaceAvailabilityText.Text = availability;
        SpaceAvailabilityText.Foreground = new SolidColorBrush(
            hasEnoughSpace
                ? System.Windows.Media.Color.FromRgb(139, 224, 181)
                : System.Windows.Media.Color.FromRgb(255, 155, 155));
        InstallButton.IsEnabled = true;
    }

    private bool TryCheckAvailableSpace(
        string installDirectory,
        out string availability,
        out string error)
    {
        availability = string.Empty;
        error = string.Empty;
        if (_payloadSizeBytes <= 0 || _backendSizeBytes <= 0)
        {
            error = "This setup package is missing its space requirement metadata.";
            availability = error;
            return false;
        }

        try
        {
            var installRoot = Path.GetPathRoot(installDirectory);
            var temporaryRoot = Path.GetPathRoot(Path.GetTempPath());
            if (string.IsNullOrWhiteSpace(installRoot) || string.IsNullOrWhiteSpace(temporaryRoot))
            {
                throw new IOException("Windows could not determine the install or temporary drive.");
            }

            var installDrive = new DriveInfo(installRoot);
            var temporaryDrive = new DriveInfo(temporaryRoot);
            if (!installDrive.IsReady || !temporaryDrive.IsReady)
            {
                throw new IOException("The install drive or Windows temporary drive is not ready.");
            }

            var temporaryRequiredBytes = checked(_backendSizeBytes + TemporarySpaceAllowanceBytes);
            var sameDrive = string.Equals(
                installDrive.Name, temporaryDrive.Name, StringComparison.OrdinalIgnoreCase);
            if (sameDrive)
            {
                var requiredBytes = checked(_payloadSizeBytes + temporaryRequiredBytes);
                var availableBytes = installDrive.AvailableFreeSpace;
                availability =
                    $"{installDrive.Name} has {FormatBytes(availableBytes)} free; " +
                    $"about {FormatBytes(requiredBytes)} is needed during setup " +
                    $"({FormatBytes(_payloadSizeBytes)} installed + {FormatBytes(temporaryRequiredBytes)} temporary).";
                if (availableBytes < requiredBytes)
                {
                    error = "There is not enough free space on the install and temporary drive.";
                    return false;
                }

                return true;
            }

            var installAvailableBytes = installDrive.AvailableFreeSpace;
            var temporaryAvailableBytes = temporaryDrive.AvailableFreeSpace;
            availability =
                $"{installDrive.Name}: {FormatBytes(installAvailableBytes)} free; " +
                $"{FormatBytes(_payloadSizeBytes)} needed for installed files.\n" +
                $"{temporaryDrive.Name}: {FormatBytes(temporaryAvailableBytes)} free; " +
                $"{FormatBytes(temporaryRequiredBytes)} needed temporarily.";
            if (installAvailableBytes < _payloadSizeBytes ||
                temporaryAvailableBytes < temporaryRequiredBytes)
            {
                error = "There is not enough free space on the install drive or Windows temporary drive.";
                return false;
            }

            return true;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or ArgumentException or OverflowException)
        {
            error = $"Could not verify available disk space: {ex.Message}";
            availability = error;
            return false;
        }
    }

    private async void OptionsButton_Click(object sender, RoutedEventArgs e)
    {
        await TransitionToAsync(OptionsPage);
    }

    private async void TermsButton_Click(object sender, RoutedEventArgs e)
    {
        await TransitionToAsync(TermsPage);
    }

    private async void TermsBackButton_Click(object sender, RoutedEventArgs e)
    {
        await TransitionToAsync(OptionsPage);
    }

    private void TermsScrollViewer_ScrollChanged(object sender, ScrollChangedEventArgs e)
    {
        if (TermsScrollViewer.VerticalOffset + TermsScrollViewer.ViewportHeight <
            TermsScrollViewer.ExtentHeight - 4)
        {
            return;
        }

        AcceptTermsBox.IsEnabled = true;
        AcceptTermsBox.ToolTip = "You have reached the end of the terms and license notices.";
    }

    private async void BackButton_Click(object sender, RoutedEventArgs e)
    {
        await TransitionToAsync(WelcomePage);
    }

    private async void BrowseButton_Click(object sender, RoutedEventArgs e)
    {
        using var dialog = new System.Windows.Forms.FolderBrowserDialog
        {
            Description = "Choose where to install Whister",
            SelectedPath = Directory.Exists(InstallPathBox.Text)
                ? InstallPathBox.Text
                : Path.GetDirectoryName(InstallPathBox.Text) ?? InstallPathBox.Text,
            ShowNewFolderButton = true
        };
        if (dialog.ShowDialog() == System.Windows.Forms.DialogResult.OK)
        {
            InstallPathBox.Text = Path.Combine(dialog.SelectedPath, "Whister");
        }
    }

    private async void InstallButton_Click(object sender, RoutedEventArgs e)
    {
        if (UnsignedBuildAcknowledgementBox.IsChecked != true)
        {
            ValidationMessage.Text =
                "Acknowledge the unsigned validation-build warning before continuing.";
            ValidationMessage.Visibility = Visibility.Visible;
            return;
        }

        if (AcceptTermsBox.IsChecked != true)
        {
            ValidationMessage.Text =
                "Read the terms and license notices, then accept them before continuing.";
            ValidationMessage.Visibility = Visibility.Visible;
            return;
        }

        if (!TryGetInstallDirectory(out var installDirectory, out var error))
        {
            ValidationMessage.Text = error;
            ValidationMessage.Visibility = Visibility.Visible;
            return;
        }

        if (!TryCheckAvailableSpace(installDirectory, out var availability, out error))
        {
            SpaceAvailabilityText.Text = availability;
            SpaceAvailabilityText.Foreground =
                new SolidColorBrush(System.Windows.Media.Color.FromRgb(255, 155, 155));
            ValidationMessage.Text = error;
            ValidationMessage.Visibility = Visibility.Visible;
            return;
        }

        ValidationMessage.Visibility = Visibility.Collapsed;
        SaveDiagnosticsConsent(MinimalDiagnosticsBox.IsChecked == true);
        await TransitionToAsync(InstallingPage);
        _isInstalling = true;
        CloseButton.IsEnabled = false;
        InstallStatus.Text = IsOnlineInstaller
            ? "Downloading the latest installer…"
            : "Preparing installation…";
        _detailedMode = DetailedProgressBox.IsChecked == true;
        InstallDetailsPanel.Visibility = _detailedMode ? Visibility.Visible : Visibility.Collapsed;
        InstallActivityText.Text = IsOnlineInstaller
            ? "Downloading and verifying the latest Whister installer…"
            : "Starting the embedded installer…";
        InstallElapsedText.Text = "Elapsed 00:00";
        InstallLogTextBox.Text = "Waiting for installer activity…";
        _lastLogContent = string.Empty;
        _lastDisplayedLog = string.Empty;
        lock (_commandOutputLock)
        {
            _commandOutput.Clear();
        }
        InstallationProgressBar.Value = 0;
        InstallationProgressBar.IsIndeterminate = true;
        InstallPercent.Text = _payloadFileCount > 0 ? "Preparing…" : string.Empty;
        var tempDirectory = Path.Combine(Path.GetTempPath(), $"WhisterSetup-{Guid.NewGuid():N}");
        var installLogPath = CreateInstallLogPath();
        _installLogPath = installLogPath;
        Directory.CreateDirectory(tempDirectory);
        File.WriteAllText(
            installLogPath,
            $"Whister setup started {DateTimeOffset.Now:O}{Environment.NewLine}" +
            $"Setup file: {Environment.ProcessPath}{Environment.NewLine}" +
            $"Online installer: {IsOnlineInstaller}{Environment.NewLine}" +
            $"Install directory: {installDirectory}{Environment.NewLine}",
            Encoding.UTF8);
        _installClock.Restart();
        StartInstallAnimations();
        _progressTimer.Start();

        try
        {
            var createDesktopShortcut = DesktopShortcutBox.IsChecked == true;
            var result = await Task.Run(() =>
                IsOnlineInstaller
                    ? RunOnlineInstaller(
                        installDirectory, createDesktopShortcut, tempDirectory, installLogPath)
                    : RunEmbeddedInstaller(
                        installDirectory, createDesktopShortcut, tempDirectory, installLogPath));
            _progressTimer.Stop();
            _installClock.Stop();
            StopInstallAnimations();
            _isInstalling = false;
            CloseButton.IsEnabled = true;

            if (result.ExitCode == 0)
            {
                InstallationProgressBar.BeginAnimation(RangeBase.ValueProperty, null);
                InstallationProgressBar.IsIndeterminate = false;
                InstallationProgressBar.Value = 100;
                InstallPercent.Text = "100%";
                InstallStatus.Text = "Installation complete.";
                await ShowInstallSuccessAnimationAsync();
                await TransitionToAsync(CompletePage);
            }
            else
            {
                var details = $"The installer exited with code {result.ExitCode}. No success was reported. " +
                              "Check that the install location is writable, then try again.";
                if (!string.IsNullOrWhiteSpace(result.LogTail))
                {
                    details += Environment.NewLine + Environment.NewLine + result.LogTail;
                }

                ErrorDetails.Text = details;
                await SendDiagnosticAsync("install");
                PreserveInstallLog(_installLogPath);
                ShowErrorLog();
                await TransitionToAsync(ErrorPage);
            }
        }
        catch (Exception ex) when (ex is IOException or InvalidOperationException or UnauthorizedAccessException
                                   or CryptographicException or JsonException or FormatException
                                   or System.ComponentModel.Win32Exception)
        {
            _progressTimer.Stop();
            _installClock.Stop();
            StopInstallAnimations();
            _isInstalling = false;
            CloseButton.IsEnabled = true;
            AppendCommandOutput($"Installation failed: {ex.Message}");
            AppendInstallLog($"Installation failed: {ex}");
            await SendDiagnosticAsync(
                ex is CryptographicException ? "verification" :
                ex is HttpRequestException or TaskCanceledException ? "network" : "install");
            PreserveInstallLog(_installLogPath);
            ErrorDetails.Text = ex.Message;
            ShowErrorLog();
            await TransitionToAsync(ErrorPage);
        }
    }

    private static bool ReadDiagnosticsConsent()
    {
        using var key = Registry.CurrentUser.OpenSubKey(@"Software\Whister\Privacy");
        return key?.GetValue("ShareMinimalDiagnostics") is int value && value == 1;
    }

    private static void SaveDiagnosticsConsent(bool enabled)
    {
        using var key = Registry.CurrentUser.CreateSubKey(@"Software\Whister\Privacy");
        key?.SetValue("ShareMinimalDiagnostics", enabled ? 1 : 0, RegistryValueKind.DWord);
    }

    private async Task SendDiagnosticAsync(string errorCategory)
    {
        if (MinimalDiagnosticsBox.IsChecked != true)
        {
            return;
        }

        try
        {
            using var content = new StringContent(
                JsonSerializer.Serialize(new
                {
                    consent = true,
                    appVersion = Assembly.GetExecutingAssembly().GetName().Version?.ToString(4) ?? "unknown",
                    platform = "windows",
                    errorCategory,
                }),
                Encoding.UTF8,
                "application/json");
            using var response = await DiagnosticsClient.PostAsync(DiagnosticsApiUrl, content);
            if (!response.IsSuccessStatusCode)
            {
                Trace.TraceWarning("Whister diagnostics endpoint returned HTTP {0}.", (int)response.StatusCode);
            }
        }
        catch (HttpRequestException ex)
        {
            Trace.TraceWarning("Could not send optional Whister diagnostics: {0}", ex.Message);
        }
        catch (TaskCanceledException ex)
        {
            Trace.TraceWarning("Optional Whister diagnostics timed out: {0}", ex.Message);
        }
    }

    private (int ExitCode, string? LogTail) RunEmbeddedInstaller(
        string installDirectory,
        bool createDesktopShortcut,
        string tempDirectory,
        string logPath)
    {
        const string payloadResourceName = "WhisterAnimatedInstaller.Payload.exe";
        var assembly = Assembly.GetExecutingAssembly();
        using var payload = assembly.GetManifestResourceStream(payloadResourceName)
            ?? throw new InvalidOperationException("The installer package is missing its embedded browser payload.");

        Directory.CreateDirectory(tempDirectory);
        var backendPath = Path.Combine(tempDirectory, "WhisterPayloadSetup.exe");

        try
        {
            File.WriteAllText(
                logPath,
                $"Whister installer started {DateTimeOffset.Now:O}{Environment.NewLine}",
                Encoding.UTF8);
            using (var destination = File.Create(backendPath))
            {
                payload.CopyTo(destination);
            }

            return RunInstallerProcess(
                backendPath, installDirectory, createDesktopShortcut, tempDirectory, logPath);
        }
        finally
        {
            CleanupTemporaryDirectory(tempDirectory);
        }
    }

    private (int ExitCode, string? LogTail) RunOnlineInstaller(
        string installDirectory,
        bool createDesktopShortcut,
        string tempDirectory,
        string logPath)
    {
        Directory.CreateDirectory(tempDirectory);
        var backendPath = Path.Combine(tempDirectory, "WhisterOnlineSetup.exe");
        using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
        AppendInstallLog($"Downloading update manifest: {UpdateManifestUrl}");
        using var manifestResponse = client.GetAsync(UpdateManifestUrl)
            .GetAwaiter().GetResult();
        var manifestText = manifestResponse.Content.ReadAsStringAsync()
            .GetAwaiter().GetResult();
        AppendInstallLog(
            $"Manifest response: {(int)manifestResponse.StatusCode} {manifestResponse.ReasonPhrase}");
        if (!manifestResponse.IsSuccessStatusCode)
        {
            var responseDetail = manifestText.Trim();
            if (responseDetail.Length > 400)
            {
                responseDetail = responseDetail[..400];
            }
            throw new InvalidOperationException(
                $"Could not download the update manifest ({(int)manifestResponse.StatusCode} " +
                $"{manifestResponse.ReasonPhrase}). {responseDetail}");
        }
        using var manifestDocument = JsonDocument.Parse(manifestText);
        var manifest = manifestDocument.RootElement;
        VerifyOnlineManifest(manifest);
        var installer = manifest.GetProperty("installer");
        var installerUrl = installer.GetProperty("url").GetString()
            ?? throw new InvalidOperationException("The online installer manifest has no URL.");
        var installerUri = new Uri(installerUrl);
        AppendInstallLog($"Downloading installer object: {installerUri}");
        if (installerUri.Scheme != Uri.UriSchemeHttps ||
            !string.Equals(installerUri.Host, "beta-updates.whisterbrowser.com",
                StringComparison.OrdinalIgnoreCase) ||
            !installerUri.AbsolutePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("The online installer URL is not trusted.");
        }

        var expectedSize = installer.GetProperty("size").GetInt64();
        var expectedHash = installer.GetProperty("sha256").GetString()?.ToLowerInvariant()
            ?? throw new InvalidOperationException("The online installer manifest has no SHA-256.");
        using var response = client.GetAsync(
            installerUri, HttpCompletionOption.ResponseHeadersRead).GetAwaiter().GetResult();
        AppendInstallLog(
            $"Installer response: {(int)response.StatusCode} {response.ReasonPhrase}");
        response.EnsureSuccessStatusCode();
        if (response.Content.Headers.ContentLength is long contentLength &&
            contentLength != expectedSize)
        {
            throw new InvalidOperationException("The online installer size does not match its manifest.");
        }

        using (var source = response.Content.ReadAsStreamAsync().GetAwaiter().GetResult())
        using (var destination = File.Create(backendPath))
        {
            var buffer = new byte[64 * 1024];
            long downloaded = 0;
            int read;
            while ((read = source.Read(buffer, 0, buffer.Length)) > 0)
            {
                destination.Write(buffer, 0, read);
                downloaded += read;
                ReportOnlineDownloadProgress(downloaded, expectedSize);
            }
        }

        ReportOnlineDownloadProgress(expectedSize, expectedSize);
        AppendCommandOutput($"Downloaded {expectedSize:N0} bytes. Verifying SHA-256…");
        if (new FileInfo(backendPath).Length != expectedSize ||
            !string.Equals(
                Convert.ToHexString(SHA256.HashData(File.ReadAllBytes(backendPath))).ToLowerInvariant(),
                expectedHash, StringComparison.Ordinal))
        {
            throw new CryptographicException("The online installer SHA-256 does not match its manifest.");
        }
        VerifyAuthenticodeSignature(
            backendPath, ReadAssemblyMetadata("WhisterTrustedSignerThumbprint")
                ?? throw new CryptographicException("The online installer signer is not configured."));

        AppendCommandOutput("SHA-256 verified. Starting the installer…");
        try
        {
            return RunInstallerProcess(
                backendPath, installDirectory, createDesktopShortcut, tempDirectory, logPath);
        }
        finally
        {
            CleanupTemporaryDirectory(tempDirectory);
        }
    }

    private static void VerifyOnlineManifest(JsonElement manifest)
    {
        var publicKey = ReadAssemblyMetadata("WhisterManifestPublicKeySpkiBase64");
        var expectedChannel = "beta";
        if (string.IsNullOrWhiteSpace(publicKey) ||
            manifest.GetProperty("schemaVersion").GetInt32() != 1 ||
            !string.Equals(manifest.GetProperty("channel").GetString(), expectedChannel,
                StringComparison.Ordinal) ||
            !System.Text.RegularExpressions.Regex.IsMatch(
                manifest.GetProperty("version").GetString() ?? string.Empty,
                @"^\d+\.\d+\.\d+\.\d+$") ||
            string.IsNullOrWhiteSpace(manifest.GetProperty("signature").GetString()))
        {
            throw new InvalidOperationException("The online installer manifest is invalid.");
        }

        var installer = manifest.GetProperty("installer");
        var installerUri = new Uri(installer.GetProperty("url").GetString()
            ?? throw new InvalidOperationException("The online installer manifest URL is missing."));
        if (installerUri.Scheme != Uri.UriSchemeHttps ||
            !string.Equals(installerUri.Host, "beta-updates.whisterbrowser.com",
                StringComparison.OrdinalIgnoreCase) ||
            !installerUri.AbsolutePath.EndsWith(".exe", StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("The online installer manifest URL is not trusted.");
        }

        var canonicalPayload = string.Join("\n",
            manifest.GetProperty("schemaVersion").GetInt32(),
            manifest.GetProperty("channel").GetString(),
            manifest.GetProperty("version").GetString(),
            manifest.GetProperty("publishedAt").GetDateTimeOffset()
                .ToUniversalTime().ToString("O", CultureInfo.InvariantCulture),
            installer.GetProperty("url").GetString(),
            installer.GetProperty("sha256").GetString(),
            installer.GetProperty("size").GetInt64()) + "\n";

        using var key = ECDsa.Create();
        key.ImportSubjectPublicKeyInfo(Convert.FromBase64String(publicKey), out _);
        if (!key.VerifyData(
                Encoding.UTF8.GetBytes(canonicalPayload),
                Convert.FromBase64String(manifest.GetProperty("signature").GetString()!),
                HashAlgorithmName.SHA256))
        {
            throw new CryptographicException("The online installer manifest signature is invalid.");
        }
    }

    private static void VerifyAuthenticodeSignature(string installerPath, string expectedThumbprint)
    {
        if (WinVerifyTrust.VerifyFile(installerPath) != 0)
        {
            throw new CryptographicException("The online installer Authenticode signature is not trusted.");
        }

        using var certificate = new X509Certificate2(
            X509Certificate.CreateFromSignedFile(installerPath));
        if (!string.Equals(
                certificate.Thumbprint?.Replace(" ", string.Empty),
                expectedThumbprint.Replace(" ", string.Empty),
                StringComparison.OrdinalIgnoreCase))
        {
            throw new CryptographicException("The online installer signer does not match Whister's release certificate.");
        }
    }

    private (int ExitCode, string? LogTail) RunInstallerProcess(
        string backendPath,
        string installDirectory,
        bool createDesktopShortcut,
        string tempDirectory,
        string logPath)
    {
        try
        {
            var startInfo = new ProcessStartInfo
            {
                FileName = backendPath,
                UseShellExecute = false,
                CreateNoWindow = true,
                WorkingDirectory = tempDirectory,
                RedirectStandardOutput = true,
                RedirectStandardError = true
            };
            using var process = new Process {StartInfo = startInfo};
            process.OutputDataReceived += (_, args) => AppendCommandOutput(args.Data);
            process.ErrorDataReceived += (_, args) => AppendCommandOutput(args.Data);
            process.StartInfo.ArgumentList.Add("/S");
            process.StartInfo.ArgumentList.Add("--quiet");
            process.StartInfo.ArgumentList.Add("/COMPONENTS=Whister Browser");
            if (createDesktopShortcut)
            {
                process.StartInfo.ArgumentList.Add("/WHISTERDESKTOP");
            }
            process.StartInfo.ArgumentList.Add($"/LOG={logPath}");
            process.StartInfo.ArgumentList.Add($"/D={installDirectory}");

            Directory.CreateDirectory(installDirectory);
            var initialFiles = SnapshotInstallFiles(installDirectory);
            using var installWatcher = CreateInstallFileWatcher(installDirectory, initialFiles);
            if (!process.Start())
            {
                throw new InvalidOperationException("Windows could not start the Whister installer.");
            }
            process.BeginOutputReadLine();
            process.BeginErrorReadLine();
            process.WaitForExit();
            process.WaitForExit();
            var logTail = process.ExitCode != 0 && File.Exists(logPath)
                ? string.Join(Environment.NewLine, File.ReadAllLines(logPath).TakeLast(15))
                : null;
            PreserveInstallLog(logPath);
            return (process.ExitCode, logTail);
        }
        finally
        {
            CleanupTemporaryDirectory(tempDirectory);
        }
    }

    private FileSystemWatcher CreateInstallFileWatcher(
        string installDirectory,
        Dictionary<string, string> knownFiles)
    {
        var watcher = new FileSystemWatcher(installDirectory)
        {
            IncludeSubdirectories = true,
            NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite | NotifyFilters.Size,
            Filter = "*",
            EnableRaisingEvents = true
        };
        watcher.Created += (_, args) => ReportInstallFileEvent(
            installDirectory, args.FullPath, knownFiles);
        watcher.Changed += (_, args) => ReportInstallFileEvent(
            installDirectory, args.FullPath, knownFiles);
        watcher.Renamed += (_, args) => ReportInstallFileEvent(
            installDirectory, args.FullPath, knownFiles);
        return watcher;
    }

    private void ReportInstallFileEvent(
        string installDirectory,
        string filePath,
        Dictionary<string, string> knownFiles)
    {
        try
        {
            if (!File.Exists(filePath))
            {
                return;
            }

            var info = new FileInfo(filePath);
            var relativePath = Path.GetRelativePath(installDirectory, filePath);
            var signature = $"{info.Length}:{info.LastWriteTimeUtc.Ticks}";
            lock (knownFiles)
            {
                if (knownFiles.TryGetValue(relativePath, out var previousSignature) &&
                    previousSignature == signature)
                {
                    return;
                }

                knownFiles[relativePath] = signature;
            }

            AppendCommandOutput($"Extracted: {relativePath}");
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not inspect changed install file: {0}", ex.Message);
        }
    }

    private void ReportInstallFileChanges(
        string installDirectory,
        Dictionary<string, string> knownFiles)
    {
        if (!Directory.Exists(installDirectory))
        {
            return;
        }

        try
        {
            foreach (var filePath in Directory.EnumerateFiles(
                         installDirectory, "*", SearchOption.AllDirectories))
            {
                var relativePath = Path.GetRelativePath(installDirectory, filePath);
                var info = new FileInfo(filePath);
                var signature = $"{info.Length}:{info.LastWriteTimeUtc.Ticks}";
                if (knownFiles.TryGetValue(relativePath, out var previousSignature) &&
                    previousSignature == signature)
                {
                    continue;
                }

                knownFiles[relativePath] = signature;
                AppendCommandOutput($"Extracted: {relativePath}");
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not inspect install files: {0}", ex.Message);
        }
    }

    private static Dictionary<string, string> SnapshotInstallFiles(string installDirectory)
    {
        var files = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        if (!Directory.Exists(installDirectory))
        {
            return files;
        }

        try
        {
            foreach (var filePath in Directory.EnumerateFiles(
                         installDirectory, "*", SearchOption.AllDirectories))
            {
                var info = new FileInfo(filePath);
                files[Path.GetRelativePath(installDirectory, filePath)] =
                    $"{info.Length}:{info.LastWriteTimeUtc.Ticks}";
            }
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not snapshot install files: {0}", ex.Message);
        }

        return files;
    }

    private static void CleanupTemporaryDirectory(string tempDirectory)
    {
        try
        {
            Directory.Delete(tempDirectory, recursive: true);
        }
        catch (IOException)
        {
            Trace.TraceWarning("Could not remove temporary Whister installer files from {0}.", tempDirectory);
        }
        catch (UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not remove temporary Whister installer files from {0}.", tempDirectory);
        }
    }

    private void ReportOnlineDownloadProgress(long downloaded, long total)
    {
        Dispatcher.Invoke(() =>
        {
            if (total <= 0)
            {
                InstallationProgressBar.IsIndeterminate = true;
                InstallPercent.Text = "Downloading…";
                InstallStatus.Text = "Downloading the latest installer…";
                return;
            }

            var progress = Math.Clamp(5 + (int)(55.0 * downloaded / total), 5, 60);
            InstallationProgressBar.IsIndeterminate = false;
            AnimateProgressTo(progress);
            InstallPercent.Text = $"{progress}%";
            InstallStatus.Text = downloaded < total
                ? $"Downloading installer ({downloaded / 1_048_576:N0} of {total / 1_048_576:N0} MiB)…"
                : "Download complete. Verifying installer…";
            InstallActivityText.Text = $"Downloaded {downloaded:N0} of {total:N0} bytes.";
        });
    }

    private bool TryGetInstallDirectory(out string installDirectory, out string error)
    {
        installDirectory = string.Empty;
        error = string.Empty;
        var enteredPath = InstallPathBox.Text.Trim();
        if (string.IsNullOrWhiteSpace(enteredPath))
        {
            error = "Choose a folder for Whister.";
            return false;
        }

        try
        {
            installDirectory = Path.GetFullPath(enteredPath);
            var root = Path.GetPathRoot(installDirectory);
            if (string.Equals(installDirectory.TrimEnd(Path.DirectorySeparatorChar),
                    root?.TrimEnd(Path.DirectorySeparatorChar), StringComparison.OrdinalIgnoreCase))
            {
                error = "Choose a folder inside a drive, not the drive itself.";
                return false;
            }

            return true;
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException)
        {
            error = "Enter a valid Windows folder path.";
            return false;
        }
    }

    private void AnimateProgress(object? sender, EventArgs e)
    {
        InstallElapsedText.Text = $"Elapsed {_installClock.Elapsed:mm\\:ss}";
        if (string.IsNullOrEmpty(_installLogPath) || !File.Exists(_installLogPath))
        {
            var waitingForInstaller = _installClock.Elapsed.TotalSeconds < 3;
            InstallStatus.Text = waitingForInstaller
                ? "Preparing installation…"
                : "Starting installer…";
            if (_detailedMode)
            {
                var earlyCommandOutput = GetCommandOutput();
                InstallActivityText.Text = waitingForInstaller
                    ? "Preparing the embedded browser installer…"
                    : "Starting the installer and waiting for its activity log…";
                if (!string.IsNullOrWhiteSpace(earlyCommandOutput))
                {
                    InstallLogTextBox.Text = earlyCommandOutput;
                    InstallLogTextBox.ScrollToEnd();
                }
            }
            return;
        }

        string logContent;
        try
        {
            using var logFile = new FileStream(
                _installLogPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            using var reader = new StreamReader(logFile, Encoding.UTF8, detectEncodingFromByteOrderMarks: true);
            logContent = reader.ReadToEnd();
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
        {
            Trace.TraceWarning("Could not read the Whister install log: {0}", ex.Message);
            InstallStatus.Text = "Installing Whister…";
            return;
        }

        var commandOutput = GetCommandOutput();
        var progressSource = string.IsNullOrWhiteSpace(commandOutput)
            ? logContent
            : $"{logContent}{Environment.NewLine}{commandOutput}";
        if (_detailedMode)
        {
            _lastLogContent = logContent;
            var visibleLog = string.Join(
                Environment.NewLine,
                logContent.Split(new[] { "\r\n", "\n" }, StringSplitOptions.RemoveEmptyEntries)
                    .TakeLast(80));
            if (!string.IsNullOrWhiteSpace(commandOutput))
            {
                visibleLog = string.IsNullOrWhiteSpace(visibleLog)
                    ? commandOutput
                    : $"{visibleLog}{Environment.NewLine}{commandOutput}";
            }
            visibleLog = string.IsNullOrWhiteSpace(visibleLog)
                ? "Installer started. Waiting for command output…"
                : visibleLog;
            UpdateInstallLogText(visibleLog);
        }

        var logLines = progressSource.Split(new[] { "\r\n", "\n" }, StringSplitOptions.None);
        var latestActivity = logLines.LastOrDefault(line => !string.IsNullOrWhiteSpace(line));
        var completedFiles = logLines.Count(
            line => line.StartsWith("File: ", StringComparison.Ordinal));
        completedFiles += logLines.Count(
            line => line.StartsWith("Extracted: ", StringComparison.Ordinal));
        if (completedFiles == 0)
        {
            completedFiles = logLines.Count(
                line => line.StartsWith("CreateShortcut: ", StringComparison.Ordinal));
        }
        if (_payloadFileCount > 0 && completedFiles > 0)
        {
            var totalFiles = Math.Max(_payloadFileCount, completedFiles);
            var progress = Math.Clamp(
                5 + (int)(85.0 * completedFiles / totalFiles), 5, 95);
            InstallationProgressBar.IsIndeterminate = false;
            AnimateProgressTo(Math.Max(InstallationProgressBar.Value, progress));
            InstallPercent.Text = $"{(int)InstallationProgressBar.Value}%";
            InstallStatus.Text = completedFiles >= totalFiles
                ? "Finishing setup…"
                : $"Installing files ({Math.Min(completedFiles, totalFiles)} of {totalFiles})…";
            if (_detailedMode)
            {
                InstallActivityText.Text = string.IsNullOrWhiteSpace(latestActivity)
                    ? $"Files written: {Math.Min(completedFiles, totalFiles)} of {totalFiles}"
                    : $"Files written: {Math.Min(completedFiles, totalFiles)} of {totalFiles}. Latest: {latestActivity}";
            }
        }

        else
        {
            InstallationProgressBar.IsIndeterminate = true;
            InstallPercent.Text = _payloadFileCount > 0 ? "Preparing…" : string.Empty;
            InstallStatus.Text = "Installing Whister…";
            if (_detailedMode)
            {
                InstallActivityText.Text = string.IsNullOrWhiteSpace(latestActivity)
                    ? "Installer is running; waiting for file progress…"
                    : $"Latest installer activity: {latestActivity}";
            }
        }
    }

    private void UpdateInstallLogText(string visibleLog)
    {
        if (string.Equals(visibleLog, _lastDisplayedLog, StringComparison.Ordinal))
        {
            return;
        }

        var appendedText = _lastDisplayedLog.Length > 0 &&
            visibleLog.StartsWith(
                _lastDisplayedLog + Environment.NewLine, StringComparison.Ordinal);
        if (appendedText)
        {
            InstallLogTextBox.AppendText(
                visibleLog[(_lastDisplayedLog.Length + Environment.NewLine.Length)..]);
        }
        else
        {
            InstallLogTextBox.Text = visibleLog;
        }

        _lastDisplayedLog = visibleLog;
        InstallLogTextBox.ScrollToEnd();
    }

    private void AnimateProgressTo(double value)
    {
        var currentValue = InstallationProgressBar.Value;
        InstallationProgressBar.BeginAnimation(RangeBase.ValueProperty, null);
        InstallationProgressBar.Value = value;
        if (Math.Abs(currentValue - value) < 0.1)
        {
            return;
        }

        InstallationProgressBar.BeginAnimation(
            RangeBase.ValueProperty,
            new DoubleAnimation(currentValue, value, TimeSpan.FromMilliseconds(320))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
            });
    }

    private void StartInstallAnimations()
    {
        InstallSpinnerRing.Opacity = 1;
        InstallSpinnerAccent.Opacity = 0.72;
        InstallCompleteMark.Opacity = 0;
        InstallCompleteScale.ScaleX = 0.65;
        InstallCompleteScale.ScaleY = 0.65;
        SpinnerRotation.Angle = 0;
        SpinnerRotation.BeginAnimation(
            RotateTransform.AngleProperty,
            new DoubleAnimation(0, 360, TimeSpan.FromSeconds(1.3))
            {
                RepeatBehavior = RepeatBehavior.Forever
            });
        SpinnerAccentRotation.Angle = 360;
        SpinnerAccentRotation.BeginAnimation(
            RotateTransform.AngleProperty,
            new DoubleAnimation(360, 0, TimeSpan.FromSeconds(0.9))
            {
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            });
        InstallAnimationScale.BeginAnimation(
            ScaleTransform.ScaleXProperty,
            new DoubleAnimation(1, 1.08, TimeSpan.FromSeconds(1.1))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            });
        InstallAnimationScale.BeginAnimation(
            ScaleTransform.ScaleYProperty,
            new DoubleAnimation(1, 1.08, TimeSpan.FromSeconds(1.1))
            {
                AutoReverse = true,
                RepeatBehavior = RepeatBehavior.Forever,
                EasingFunction = new SineEase { EasingMode = EasingMode.EaseInOut }
            });
    }

    private void StopInstallAnimations()
    {
        SpinnerRotation.BeginAnimation(RotateTransform.AngleProperty, null);
        SpinnerAccentRotation.BeginAnimation(RotateTransform.AngleProperty, null);
        InstallAnimationScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
        InstallAnimationScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);
        SpinnerRotation.Angle = 0;
        SpinnerAccentRotation.Angle = 0;
        InstallAnimationScale.ScaleX = 1;
        InstallAnimationScale.ScaleY = 1;
    }

    private async Task ShowInstallSuccessAnimationAsync()
    {
        SpinnerRotation.BeginAnimation(RotateTransform.AngleProperty, null);
        SpinnerAccentRotation.BeginAnimation(RotateTransform.AngleProperty, null);
        InstallAnimationScale.BeginAnimation(ScaleTransform.ScaleXProperty, null);
        InstallAnimationScale.BeginAnimation(ScaleTransform.ScaleYProperty, null);

        var shrink = new DoubleAnimation(1, 0.82, TimeSpan.FromMilliseconds(260))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
        };
        InstallAnimationScale.BeginAnimation(ScaleTransform.ScaleXProperty, shrink);
        InstallAnimationScale.BeginAnimation(
            ScaleTransform.ScaleYProperty,
            new DoubleAnimation(1, 0.82, shrink.Duration)
            {
                EasingFunction = shrink.EasingFunction
            });
        await Task.Delay(shrink.Duration.TimeSpan);

        InstallSpinnerRing.BeginAnimation(OpacityProperty, new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(180)));
        InstallSpinnerAccent.BeginAnimation(OpacityProperty, new DoubleAnimation(0.72, 0, TimeSpan.FromMilliseconds(180)));
        InstallCompleteMark.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(220)));
        InstallCompleteScale.BeginAnimation(
            ScaleTransform.ScaleXProperty,
            new DoubleAnimation(0.65, 1, TimeSpan.FromMilliseconds(300))
            {
                EasingFunction = new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = 0.35 }
            });
        InstallCompleteScale.BeginAnimation(
            ScaleTransform.ScaleYProperty,
            new DoubleAnimation(0.65, 1, TimeSpan.FromMilliseconds(300))
            {
                EasingFunction = new BackEase { EasingMode = EasingMode.EaseOut, Amplitude = 0.35 }
            });
        await Task.Delay(360);
    }

    private async void FinishButton_Click(object sender, RoutedEventArgs e)
    {
        if (LaunchBrowserBox.IsChecked == true)
        {
            var installDirectory = Path.GetFullPath(InstallPathBox.Text.Trim());
            try
            {
                Process.Start(new ProcessStartInfo(Path.Combine(installDirectory, "chrome.exe"))
                {
                    UseShellExecute = true
                });
            }
            catch (Exception ex) when (ex is IOException or InvalidOperationException or UnauthorizedAccessException
                                       or System.ComponentModel.Win32Exception)
            {
                ErrorDetails.Text = $"Whister installed, but could not be opened: {ex.Message}";
                await TransitionToAsync(ErrorPage);
                return;
            }
        }

        Close();
    }

    private async void BackFromErrorButton_Click(object sender, RoutedEventArgs e)
    {
        await TransitionToAsync(OptionsPage);
    }

    private async Task TransitionToAsync(Grid nextPage)
    {
        var currentPage = new[] { WelcomePage, OptionsPage, TermsPage, InstallingPage, CompletePage, ErrorPage }
            .FirstOrDefault(page => page.Visibility == Visibility.Visible);

        if (currentPage == nextPage)
        {
            return;
        }

        if (currentPage is not null)
        {
            var exit = new DoubleAnimation(1, 0, TimeSpan.FromMilliseconds(130))
            {
                EasingFunction = new CubicEase { EasingMode = EasingMode.EaseIn }
            };
            currentPage.BeginAnimation(OpacityProperty, exit);
            await Task.Delay(exit.Duration.TimeSpan);
            currentPage.Visibility = Visibility.Collapsed;
        }

        nextPage.Visibility = Visibility.Visible;
        nextPage.Opacity = 0;
        var transform = (TranslateTransform)nextPage.RenderTransform;
        transform.Y = 12;

        var enterOpacity = new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(280))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        };
        var enterPosition = new DoubleAnimation(12, 0, TimeSpan.FromMilliseconds(360))
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut }
        };
        nextPage.BeginAnimation(OpacityProperty, enterOpacity);
        transform.BeginAnimation(TranslateTransform.YProperty, enterPosition);
    }

    private void ShowPage(Grid page)
    {
        page.Visibility = Visibility.Visible;
        page.Opacity = 1;
        foreach (var other in new[] { WelcomePage, OptionsPage, TermsPage, InstallingPage, CompletePage, ErrorPage })
        {
            if (other != page)
            {
                other.Visibility = Visibility.Collapsed;
            }
        }
    }

    private void TitleBar_MouseLeftButtonDown(object sender, MouseButtonEventArgs e)
    {
        if (e.ButtonState == MouseButtonState.Pressed)
        {
            DragMove();
        }
    }

    private void CloseButton_Click(object sender, RoutedEventArgs e)
    {
        Close();
    }

    private void ShowErrorLog()
    {
        if (string.IsNullOrWhiteSpace(_installLogPath) || !File.Exists(_installLogPath))
        {
            ErrorLogTextBox.Text = "No diagnostic log was available.";
            ErrorLogPathText.Text = string.Empty;
            return;
        }

        try
        {
            ErrorLogTextBox.Text = string.Join(
                Environment.NewLine,
                File.ReadAllLines(_installLogPath).TakeLast(80));
        }
        catch (IOException)
        {
            ErrorLogTextBox.Text = "The diagnostic log could not be read.";
        }

        ErrorLogPathText.Text = $"Diagnostic log: {_installLogPath}";
    }

    private void CopyDiagnosticLogButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            System.Windows.Clipboard.SetText(File.Exists(_installLogPath)
                ? File.ReadAllText(_installLogPath)
                : ErrorLogTextBox.Text);
            ErrorLogPathText.Text = "Diagnostic log copied to the clipboard.";
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.ExternalException)
        {
            ErrorLogPathText.Text = $"Could not copy the diagnostic log: {ex.Message}";
        }
    }

    private void OpenLogFolderButton_Click(object sender, RoutedEventArgs e)
    {
        try
        {
            var logPath = _installLogPath;
            var logDirectory = string.IsNullOrWhiteSpace(logPath)
                ? Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                    "Whister", "InstallerLogs")
                : Path.GetDirectoryName(logPath);
            if (string.IsNullOrWhiteSpace(logDirectory))
            {
                throw new IOException("The diagnostic log folder is unavailable.");
            }

            Directory.CreateDirectory(logDirectory);
            Process.Start(new ProcessStartInfo
            {
                FileName = "explorer.exe",
                Arguments = $"/select,\"{logPath}\"",
                UseShellExecute = true
            });
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.ComponentModel.Win32Exception)
        {
            ErrorLogPathText.Text = $"Could not open the diagnostic log folder: {ex.Message}";
        }
    }
}
