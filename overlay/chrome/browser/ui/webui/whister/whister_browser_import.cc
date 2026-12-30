#include "chrome/browser/ui/webui/whister/whister_browser_import.h"

#include <optional>
#include <string>
#include <string_view>
#include <utility>

#include "base/base64.h"
#include "base/files/file_enumerator.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/memory/ref_counted_memory.h"
#include "base/path_service.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "build/build_config.h"
#include "components/bookmarks/browser/bookmark_model.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "url/gurl.h"

#if BUILDFLAG(IS_WIN)
#include <shellapi.h>

#include "base/base_paths_win.h"
#include "base/win/registry.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/gfx/image/image.h"
#include "ui/gfx/win/icon_util.h"
#endif

namespace whister {
namespace {

#if BUILDFLAG(IS_WIN)

struct BrowserSpec {
  const char* id;
  const char* name;
  const char* import_kind;
  int profile_base_key;
  const wchar_t* profile_relative_path;
  const wchar_t* app_paths_exe;
  int install_base_key;
  const wchar_t* install_relative_path;
};

// Profile roots are the default Windows locations. A leftover profile folder
// is not enough: the matching executable or App Paths registration must exist.
// Chromium's built-in importer handles Firefox and Edge. Other Chromium-family
// browsers use Whister's bookmark copy after the user asks.
constexpr BrowserSpec kBrowsers[] = {
    {"chrome", "Google Chrome", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome\\User Data", L"chrome.exe", base::DIR_PROGRAM_FILES,
     L"Google\\Chrome\\Application\\chrome.exe"},
    {"chrome", "Google Chrome", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome\\User Data", L"chrome.exe", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome\\Application\\chrome.exe"},
    {"chrome-beta", "Google Chrome Beta", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome Beta\\User Data", L"chrome.exe", base::DIR_PROGRAM_FILES,
     L"Google\\Chrome Beta\\Application\\chrome.exe"},
    {"edge", "Microsoft Edge", "importer", base::DIR_LOCAL_APP_DATA,
     L"Microsoft\\Edge\\User Data", L"msedge.exe", base::DIR_PROGRAM_FILESX86,
     L"Microsoft\\Edge\\Application\\msedge.exe"},
    {"edge", "Microsoft Edge", "importer", base::DIR_LOCAL_APP_DATA,
     L"Microsoft\\Edge\\User Data", L"msedge.exe", base::DIR_PROGRAM_FILES,
     L"Microsoft\\Edge\\Application\\msedge.exe"},
    {"brave", "Brave", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"BraveSoftware\\Brave-Browser\\User Data", L"brave.exe",
     base::DIR_PROGRAM_FILES, L"BraveSoftware\\Brave-Browser\\Application\\brave.exe"},
    {"brave", "Brave", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"BraveSoftware\\Brave-Browser\\User Data", L"brave.exe",
     base::DIR_LOCAL_APP_DATA,
     L"BraveSoftware\\Brave-Browser\\Application\\brave.exe"},
    {"helium", "Helium", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"imput\\Helium\\User Data", L"chrome.exe", base::DIR_LOCAL_APP_DATA,
     L"imput\\Helium\\Application\\chrome.exe"},
    {"vivaldi", "Vivaldi", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Vivaldi\\User Data", L"vivaldi.exe", base::DIR_LOCAL_APP_DATA,
     L"Vivaldi\\Application\\vivaldi.exe"},
    {"opera", "Opera", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"Opera Software\\Opera Stable", L"opera.exe", base::DIR_LOCAL_APP_DATA,
     L"Programs\\Opera\\opera.exe"},
    {"opera", "Opera", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"OperaSoftware\\Opera Stable", L"opera.exe", base::DIR_LOCAL_APP_DATA,
     L"Programs\\Opera\\opera.exe"},
    {"opera-gx", "Opera GX", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"Opera Software\\Opera GX Stable", L"opera.exe", base::DIR_LOCAL_APP_DATA,
     L"Programs\\Opera GX\\opera.exe"},
    {"firefox", "Firefox", "importer", base::DIR_ROAMING_APP_DATA,
     L"Mozilla\\Firefox", L"firefox.exe", base::DIR_PROGRAM_FILES,
     L"Mozilla Firefox\\firefox.exe"},
};

base::FilePath PathFromKey(int key, const wchar_t* relative) {
  base::FilePath base;
  if (!base::PathService::Get(key, &base)) {
    return base::FilePath();
  }
  return relative ? base.Append(relative) : base;
}

base::FilePath AppPathsExecutable(const wchar_t* exe_name) {
  if (!exe_name) {
    return base::FilePath();
  }
  const std::wstring key_path =
      std::wstring(L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\App Paths\\") +
      exe_name;
  for (HKEY root : {HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE}) {
    base::win::RegKey key(root, key_path.c_str(), KEY_READ);
    std::wstring value;
    if (key.Valid() && key.ReadValue(L"", &value) == ERROR_SUCCESS &&
        !value.empty()) {
      const base::FilePath path(value);
      if (base::PathExists(path)) {
        return path;
      }
    }
  }
  return base::FilePath();
}

base::FilePath BrowserExecutablePath(const BrowserSpec& spec) {
  const base::FilePath install =
      PathFromKey(spec.install_base_key, spec.install_relative_path);
  if (!install.empty() && base::PathExists(install)) {
    return install;
  }
  // Helium ships chrome.exe under its own folder. Do not treat a Chrome App
  // Paths registration as proof that Helium is installed.
  if (std::string(spec.id) == "helium") {
    return base::FilePath();
  }
  return AppPathsExecutable(spec.app_paths_exe);
}

std::string IconDataUrlFromExecutable(const base::FilePath& executable) {
  if (executable.empty()) {
    return std::string();
  }
  HICON icon = nullptr;
  if (ExtractIconExW(executable.value().c_str(), 0, &icon, nullptr, 1) == 0 ||
      !icon) {
    return std::string();
  }
  const SkBitmap bitmap = IconUtil::CreateSkBitmapFromHICON(icon);
  DestroyIcon(icon);
  if (bitmap.isNull()) {
    return std::string();
  }
  const scoped_refptr<base::RefCountedMemory> png =
      gfx::Image::CreateFrom1xBitmap(bitmap).As1xPNGBytes();
  if (!png || png->size() == 0) {
    return std::string();
  }
  return std::string("data:image/png;base64,") + base::Base64Encode(*png);
}

bool IsOwnUserDataDir(const base::FilePath& root,
                      const base::FilePath& own_user_data_dir) {
  if (own_user_data_dir.empty() || root.empty()) {
    return false;
  }
  if (base::FilePath::CompareEqualIgnoreCase(root.value(),
                                             own_user_data_dir.value())) {
    return true;
  }
  return base::FilePath::CompareEqualIgnoreCase(
      root.value(), own_user_data_dir.DirName().value());
}

#endif  // BUILDFLAG(IS_WIN)

base::FilePath FindBookmarksFile(const base::FilePath& profile_root) {
  const base::FilePath direct = profile_root.Append(FILE_PATH_LITERAL("Bookmarks"));
  if (base::PathExists(direct)) {
    return direct;
  }
  const base::FilePath defaults =
      profile_root.Append(FILE_PATH_LITERAL("Default"))
          .Append(FILE_PATH_LITERAL("Bookmarks"));
  if (base::PathExists(defaults)) {
    return defaults;
  }
  base::FileEnumerator enumerator(profile_root, false,
                                  base::FileEnumerator::DIRECTORIES);
  for (base::FilePath dir = enumerator.Next(); !dir.empty();
       dir = enumerator.Next()) {
    const base::FilePath candidate =
        dir.Append(FILE_PATH_LITERAL("Bookmarks"));
    if (base::PathExists(candidate)) {
      return candidate;
    }
  }
  return base::FilePath();
}

int AddBookmarkNode(bookmarks::BookmarkModel* model,
                    const bookmarks::BookmarkNode* parent,
                    const base::DictValue& node) {
  const std::string* type = node.FindString("type");
  const std::string* name = node.FindString("name");
  const std::u16string title =
      base::UTF8ToUTF16(name ? *name : std::string());
  if (type && *type == "url") {
    const std::string* url = node.FindString("url");
    if (!url) {
      return 0;
    }
    GURL parsed(*url);
    if (!parsed.is_valid() || !parsed.SchemeIsHTTPOrHTTPS()) {
      return 0;
    }
    model->AddURL(parent, parent->children().size(), title, parsed);
    return 1;
  }
  if (type && *type == "folder") {
    const bookmarks::BookmarkNode* folder =
        model->AddFolder(parent, parent->children().size(), title);
    int added = 0;
    const base::ListValue* children = node.FindList("children");
    if (!children) {
      return 0;
    }
    for (const base::Value& child : *children) {
      if (child.is_dict()) {
        added += AddBookmarkNode(model, folder, child.GetDict());
      }
    }
    return added;
  }
  return 0;
}

}  // namespace

std::vector<DetectedBrowser> DetectInstalledBrowsers(
    const base::FilePath& own_user_data_dir) {
  std::vector<DetectedBrowser> found;
#if BUILDFLAG(IS_WIN)
  for (const BrowserSpec& spec : kBrowsers) {
    bool already = false;
    for (const DetectedBrowser& existing : found) {
      if (existing.id == spec.id) {
        already = true;
        break;
      }
    }
    if (already) {
      continue;
    }
    const base::FilePath root =
        PathFromKey(spec.profile_base_key, spec.profile_relative_path);
    if (root.empty() || !base::DirectoryExists(root)) {
      continue;
    }
    if (IsOwnUserDataDir(root, own_user_data_dir)) {
      continue;
    }
    const base::FilePath executable = BrowserExecutablePath(spec);
    if (executable.empty()) {
      continue;
    }
    DetectedBrowser browser{spec.id, spec.name, spec.import_kind, root};
    browser.executable_path = executable;
    browser.icon_data_url = IconDataUrlFromExecutable(executable);
    found.push_back(std::move(browser));
  }
#endif
  return found;
}

base::ListValue DetectedBrowsersToValue(
    const std::vector<DetectedBrowser>& browsers) {
  base::ListValue list;
  for (const DetectedBrowser& browser : browsers) {
    base::DictValue entry;
    entry.Set("id", browser.id);
    entry.Set("name", browser.name);
    entry.Set("importKind", browser.import_kind);
    if (!browser.icon_data_url.empty()) {
      entry.Set("iconDataUrl", browser.icon_data_url);
    }
    list.Append(std::move(entry));
  }
  return list;
}

const DetectedBrowser* FindDetectedBrowser(
    const std::vector<DetectedBrowser>& browsers,
    const std::string& id) {
  for (const DetectedBrowser& browser : browsers) {
    if (browser.id == id) {
      return &browser;
    }
  }
  return nullptr;
}

bool ReadChromiumBookmarksJson(const DetectedBrowser& browser,
                               std::string* json) {
  if (!json || browser.import_kind != "bookmarks") {
    return false;
  }
  const base::FilePath file = FindBookmarksFile(browser.profile_root);
  return !file.empty() && base::ReadFileToString(file, json);
}

int ImportChromiumBookmarksJson(bookmarks::BookmarkModel* model,
                                const std::string& browser_name,
                                const std::string& json) {
  if (!model || !model->loaded()) {
    return -1;
  }
  std::optional<base::Value> parsed = base::JSONReader::Read(json, 0);
  if (!parsed || !parsed->is_dict()) {
    return -1;
  }
  const base::DictValue* roots = parsed->GetDict().FindDict("roots");
  if (!roots) {
    return -1;
  }
  const bookmarks::BookmarkNode* folder = model->AddFolder(
      model->bookmark_bar_node(), model->bookmark_bar_node()->children().size(),
      base::UTF8ToUTF16(browser_name));
  int added = 0;
  constexpr std::string_view kRoots[] = {"bookmark_bar", "other", "synced"};
  for (std::string_view root_name : kRoots) {
    const base::DictValue* root = roots->FindDict(root_name);
    if (!root) {
      continue;
    }
    const base::ListValue* children = root->FindList("children");
    if (!children) {
      continue;
    }
    for (const base::Value& child : *children) {
      if (child.is_dict()) {
        added += AddBookmarkNode(model, folder, child.GetDict());
      }
    }
  }
  return added;
}

}  // namespace whister
