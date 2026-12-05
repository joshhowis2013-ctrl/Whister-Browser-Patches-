using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;

const int ManifestMaximumBytes = 64 * 1024;
const string VersionPattern = @"^\d+\.\d+\.\d+\.\d+$";
var updaterDirectory = AppContext.BaseDirectory;
var configPath = Path.Combine(updaterDirectory, "updater-config.json");
var statePath = Path.Combine(updaterDirectory, "update-state.json");
var mutex = new Mutex(false, @"Local\WhisterBrowserUpdater");

if (!mutex.WaitOne(TimeSpan.Zero))
{
    return 0;
}

try
{
    CleanupOldUpdaterExecutables(updaterDirectory);
    var config = LoadConfig(configPath);
    if (args.Contains("--check", StringComparer.OrdinalIgnoreCase) && !ShouldCheck(statePath, config.CheckIntervalHours))
    {
        return 0;
    }

    var manifest = await DownloadAndVerifyManifestAsync(config);
    if (CompareVersions(manifest.Version, config.CurrentVersion) <= 0)
    {
        WriteState(statePath);
        return 0;
    }

    var installDirectory = GetInstallDirectory();
    var installerPath = await DownloadInstallerAsync(manifest, updaterDirectory);
    VerifyAuthenticodeSignature(installerPath, config.TrustedSignerThumbprint);

    await CloseBrowserAndWaitAsync(installDirectory);
    using var installer = Process.Start(new ProcessStartInfo(installerPath, "/S")
    {
        UseShellExecute = false,
        WorkingDirectory = installDirectory,
    }) ?? throw new InvalidOperationException("The update installer could not be started.");
    await installer.WaitForExitAsync();
    if (installer.ExitCode != 0)
    {
        throw new InvalidOperationException(
            $"The update installer exited with code {installer.ExitCode}.");
    }

    WriteState(statePath);
    return 0;
}
catch (Exception exception)
{
    Console.Error.WriteLine($"Whister update failed: {exception.Message}");
    return 1;
}
finally
{
    mutex.ReleaseMutex();
    mutex.Dispose();
}

static UpdaterConfig LoadConfig(string path)
{
    if (!File.Exists(path))
    {
        throw new InvalidOperationException($"Updater configuration is missing: {path}");
    }

    var config = JsonSerializer.Deserialize<UpdaterConfig>(File.ReadAllText(path))
        ?? throw new InvalidOperationException("Updater configuration is invalid.");

    if (!Uri.TryCreate(config.FeedUrl, UriKind.Absolute, out var feedUri) ||
        feedUri.Scheme != Uri.UriSchemeHttps ||
        !string.Equals(feedUri.Host, "beta-updates.whisterbrowser.com", StringComparison.OrdinalIgnoreCase))
    {
        throw new InvalidOperationException("The update feed must use the Whister HTTPS update domain.");
    }

    if (!Regex.IsMatch(config.CurrentVersion, VersionPattern) ||
        string.IsNullOrWhiteSpace(config.ManifestPublicKeySpkiBase64) ||
        string.IsNullOrWhiteSpace(config.TrustedSignerThumbprint))
    {
        throw new InvalidOperationException(
            "Updates are disabled until a release version, manifest public key, and Authenticode signer thumbprint are configured.");
    }

    return config;
}

static bool ShouldCheck(string statePath, int intervalHours)
{
    if (!File.Exists(statePath))
    {
        return true;
    }

    var state = JsonSerializer.Deserialize<UpdateState>(File.ReadAllText(statePath));
    return state?.LastCheckedUtc is null ||
        DateTimeOffset.UtcNow - state.LastCheckedUtc.Value >= TimeSpan.FromHours(Math.Max(1, intervalHours));
}

static async Task<UpdateManifest> DownloadAndVerifyManifestAsync(UpdaterConfig config)
{
    using var client = new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
    client.DefaultRequestHeaders.CacheControl = new System.Net.Http.Headers.CacheControlHeaderValue { NoCache = true };
    using var response = await client.GetAsync(config.FeedUrl, HttpCompletionOption.ResponseHeadersRead);
    response.EnsureSuccessStatusCode();

    if (response.Content.Headers.ContentLength is > ManifestMaximumBytes)
    {
        throw new InvalidOperationException("The update manifest is too large.");
    }

    var manifestText = await response.Content.ReadAsStringAsync();
    if (Encoding.UTF8.GetByteCount(manifestText) > ManifestMaximumBytes)
    {
        throw new InvalidOperationException("The update manifest is too large.");
    }

    var manifest = JsonSerializer.Deserialize<UpdateManifest>(manifestText)
        ?? throw new InvalidOperationException("The update manifest is invalid.");
    ValidateManifest(manifest, config);

    using var key = ECDsa.Create();
    key.ImportSubjectPublicKeyInfo(Convert.FromBase64String(config.ManifestPublicKeySpkiBase64), out _);
    if (!key.VerifyData(Encoding.UTF8.GetBytes(CanonicalManifestPayload(manifest)),
        Convert.FromBase64String(manifest.Signature), HashAlgorithmName.SHA256))
    {
        throw new CryptographicException("The update manifest signature is invalid.");
    }

    return manifest;
}

static void ValidateManifest(UpdateManifest manifest, UpdaterConfig config)
{
    if (manifest.SchemaVersion != 1 ||
        !string.Equals(manifest.Channel, config.Channel, StringComparison.Ordinal) ||
        !Regex.IsMatch(manifest.Version, VersionPattern) ||
        !Uri.TryCreate(manifest.Installer.Url, UriKind.Absolute, out var installerUri) ||
        installerUri.Scheme != Uri.UriSchemeHttps ||
        !string.Equals(installerUri.Host, "beta-updates.whisterbrowser.com", StringComparison.OrdinalIgnoreCase) ||
        !Regex.IsMatch(manifest.Installer.Sha256, "^[a-f0-9]{64}$", RegexOptions.CultureInvariant) ||
        manifest.Installer.Size <= 0 ||
        string.IsNullOrWhiteSpace(manifest.Signature))
    {
        throw new InvalidOperationException("The update manifest contains invalid values.");
    }
}

static string CanonicalManifestPayload(UpdateManifest manifest) => string.Join("\n",
    manifest.SchemaVersion,
    manifest.Channel,
    manifest.Version,
    manifest.PublishedAt.ToUniversalTime().ToString("O"),
    manifest.Installer.Url,
    manifest.Installer.Sha256,
    manifest.Installer.Size) + "\n";

static async Task<string> DownloadInstallerAsync(UpdateManifest manifest, string updaterDirectory)
{
    var updateDirectory = Path.Combine(updaterDirectory, "downloads");
    Directory.CreateDirectory(updateDirectory);
    var installerPath = Path.Combine(updateDirectory, $"WhisterSetup-{manifest.Version}.exe");
    var temporaryPath = installerPath + ".partial";

    using var client = new HttpClient { Timeout = TimeSpan.FromMinutes(30) };
    using var response = await client.GetAsync(manifest.Installer.Url, HttpCompletionOption.ResponseHeadersRead);
    response.EnsureSuccessStatusCode();
    if (response.Content.Headers.ContentLength is long length && length != manifest.Installer.Size)
    {
        throw new InvalidOperationException("The installer size does not match the manifest.");
    }

    await using (var source = await response.Content.ReadAsStreamAsync())
    await using (var destination = File.Create(temporaryPath))
    {
        await source.CopyToAsync(destination);
    }

    if (new FileInfo(temporaryPath).Length != manifest.Installer.Size ||
        !string.Equals(Convert.ToHexString(SHA256.HashData(await File.ReadAllBytesAsync(temporaryPath))).ToLowerInvariant(),
            manifest.Installer.Sha256, StringComparison.Ordinal))
    {
        File.Delete(temporaryPath);
        throw new CryptographicException("The installer checksum does not match the manifest.");
    }

    File.Move(temporaryPath, installerPath, true);
    return installerPath;
}

static void VerifyAuthenticodeSignature(string installerPath, string expectedThumbprint)
{
    if (WinVerifyTrust.VerifyFile(installerPath) != 0)
    {
        throw new CryptographicException("The installer Authenticode signature is not trusted by Windows.");
    }

    using var certificate = X509CertificateLoader.LoadCertificateFromFile(installerPath);
    if (!string.Equals(certificate.Thumbprint?.Replace(" ", string.Empty), expectedThumbprint.Replace(" ", string.Empty),
        StringComparison.OrdinalIgnoreCase))
    {
        throw new CryptographicException("The installer signer does not match the configured Whister release certificate.");
    }
}

static async Task WaitForBrowserExitAsync(string browserPath)
{
    var timeout = DateTimeOffset.UtcNow.AddMinutes(2);
    while (DateTimeOffset.UtcNow < timeout)
    {
        if (GetBrowserProcessIds(browserPath).Count == 0)
        {
            return;
        }

        await Task.Delay(TimeSpan.FromSeconds(2));
    }

    if (GetBrowserProcessIds(browserPath).Count > 0)
    {
        throw new TimeoutException(
            "Whister Browser did not close within two minutes. The update was not installed.");
    }
}

static async Task CloseBrowserAndWaitAsync(string installDirectory)
{
    var browserPath = Path.GetFullPath(Path.Combine(installDirectory, "chrome.exe"));
    var browserProcessIds = GetBrowserProcessIds(browserPath);
    if (browserProcessIds.Count == 0)
    {
        return;
    }

    var processIdSet = browserProcessIds.Select(static id => (uint)id).ToHashSet();
    var closeWindow = NativeMethods.CreateCloseWindowCallback(processIdSet);
    if (!NativeMethods.EnumWindows(closeWindow, IntPtr.Zero))
    {
        throw new System.ComponentModel.Win32Exception(
            Marshal.GetLastWin32Error(), "Could not request Whister Browser to close.");
    }

    await WaitForBrowserExitAsync(browserPath);
}

static string GetInstallDirectory()
{
    using var key = Registry.CurrentUser.OpenSubKey(@"Software\Whister");
    var installDirectory = key?.GetValue("InstallDir") as string;
    if (string.IsNullOrWhiteSpace(installDirectory))
    {
        throw new InvalidOperationException(
            "The registered Whister installation directory is missing. Refusing to install a second copy.");
    }

    installDirectory = Path.GetFullPath(installDirectory);
    if (!File.Exists(Path.Combine(installDirectory, "chrome.exe")))
    {
        throw new InvalidOperationException(
            "The registered Whister installation could not be found. Refusing to install a second copy.");
    }

    return installDirectory;
}

static List<int> GetBrowserProcessIds(string expectedBrowserPath)
{
    var processIds = new List<int>();

    foreach (var process in Process.GetProcessesByName("chrome"))
    {
        try
        {
            if (string.Equals(process.MainModule?.FileName, expectedBrowserPath,
                StringComparison.OrdinalIgnoreCase))
            {
                processIds.Add(process.Id);
            }
        }
        catch (InvalidOperationException)
        {
            // A process may exit while its executable path is being read.
        }
        catch (System.ComponentModel.Win32Exception exception)
        {
            throw new InvalidOperationException(
                $"Could not inspect a running Chrome process. Refusing to install an update: {exception.Message}",
                exception);
        }
        finally
        {
            process.Dispose();
        }
    }

    return processIds;
}

static void CleanupOldUpdaterExecutables(string updaterDirectory)
{
    var currentExecutable = Environment.ProcessPath;
    if (string.IsNullOrWhiteSpace(currentExecutable) ||
        !Regex.IsMatch(Path.GetFileNameWithoutExtension(currentExecutable),
            @"^WhisterUpdater-\d+\.\d+\.\d+\.\d+$", RegexOptions.CultureInvariant))
    {
        return;
    }

    foreach (var path in Directory.EnumerateFiles(updaterDirectory, "WhisterUpdater*.exe"))
    {
        if (string.Equals(Path.GetFullPath(path), Path.GetFullPath(currentExecutable),
            StringComparison.OrdinalIgnoreCase))
        {
            continue;
        }

        try
        {
            File.Delete(path);
        }
        catch (IOException exception)
        {
            Console.Error.WriteLine($"Could not remove old updater '{path}': {exception.Message}");
        }
        catch (UnauthorizedAccessException exception)
        {
            Console.Error.WriteLine($"Could not remove old updater '{path}': {exception.Message}");
        }
    }
}

static int CompareVersions(string left, string right) =>
    new Version(left).CompareTo(new Version(right));

static void WriteState(string path) =>
    File.WriteAllText(path, JsonSerializer.Serialize(new UpdateState(DateTimeOffset.UtcNow)));

internal sealed record UpdaterConfig(
    string FeedUrl,
    string Channel,
    string CurrentVersion,
    string ManifestPublicKeySpkiBase64,
    string TrustedSignerThumbprint,
    int CheckIntervalHours);

internal sealed record UpdateState(DateTimeOffset? LastCheckedUtc);

internal sealed record UpdateManifest(
    int SchemaVersion,
    string Channel,
    string Version,
    DateTimeOffset PublishedAt,
    InstallerInfo Installer,
    string Signature);

internal sealed record InstallerInfo(string Url, string Sha256, long Size);

internal static class NativeMethods
{
    private const uint WmClose = 0x0010;

    internal static EnumWindowsProc CreateCloseWindowCallback(HashSet<uint> processIds) =>
        (window, _) =>
        {
            if (IsWindowVisible(window))
            {
                GetWindowThreadProcessId(window, out var processId);
                if (processIds.Contains(processId) &&
                    !PostMessage(window, WmClose, IntPtr.Zero, IntPtr.Zero))
                {
                    Console.Error.WriteLine(
                        $"Could not request Whister window {window} to close: {Marshal.GetLastWin32Error()}");
                }
            }

            return true;
        };

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static extern bool EnumWindows(EnumWindowsProc callback, IntPtr lParam);

    [DllImport("user32.dll")]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static extern bool IsWindowVisible(IntPtr window);

    [DllImport("user32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    internal static extern bool PostMessage(IntPtr window, uint message, IntPtr wParam, IntPtr lParam);

    [DllImport("user32.dll")]
    internal static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);

    [return: MarshalAs(UnmanagedType.Bool)]
    internal delegate bool EnumWindowsProc(IntPtr window, IntPtr lParam);
}
