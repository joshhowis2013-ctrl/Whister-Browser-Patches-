#include "chrome/browser/ui/webui/whister/whister_browser_import.h"

#include <optional>
#include <string>
#include <string_view>

#include "base/files/file_enumerator.h"
#include "base/files/file_path.h"
#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/path_service.h"
#include "base/strings/utf_string_conversions.h"
#include "base/values.h"
#include "build/build_config.h"
#include "components/bookmarks/browser/bookmark_model.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "url/gurl.h"

#if BUILDFLAG(IS_WIN)
#include "base/base_paths_win.h"
#endif

namespace whister {
namespace {

#if BUILDFLAG(IS_WIN)

struct BrowserSpec {
  const char* id;
  const char* name;
  const char* import_kind;
  int base_key;
  const wchar_t* relative_path;
};

// Paths are the default Windows profile roots:
// Chrome and Chromium: Chromium user-data-dir documentation.
// Edge: %LOCALAPPDATA%\Microsoft\Edge\User Data.
// Brave: %LOCALAPPDATA%\BraveSoftware\Brave-Browser\User Data.
// Helium: %LOCALAPPDATA%\imput\Helium\User Data.
// Vivaldi: %LOCALAPPDATA%\Vivaldi\User Data.
// Opera: %APPDATA%\Opera Software\Opera Stable, and the OperaSoftware spelling
// used by some Opera builds.
// Opera GX: %APPDATA%\Opera Software\Opera GX Stable.
// Firefox: %APPDATA%\Mozilla\Firefox.
constexpr BrowserSpec kBrowsers[] = {
    {"chrome", "Google Chrome", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome\\User Data"},
    {"chrome-beta", "Google Chrome Beta", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Google\\Chrome Beta\\User Data"},
    {"chromium", "Chromium", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Chromium\\User Data"},
    {"edge", "Microsoft Edge", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Microsoft\\Edge\\User Data"},
    {"brave", "Brave", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"BraveSoftware\\Brave-Browser\\User Data"},
    {"helium", "Helium", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"imput\\Helium\\User Data"},
    {"vivaldi", "Vivaldi", "bookmarks", base::DIR_LOCAL_APP_DATA,
     L"Vivaldi\\User Data"},
    {"opera", "Opera", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"Opera Software\\Opera Stable"},
    {"opera", "Opera", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"OperaSoftware\\Opera Stable"},
    {"opera-gx", "Opera GX", "bookmarks", base::DIR_ROAMING_APP_DATA,
     L"Opera Software\\Opera GX Stable"},
    {"firefox", "Firefox", "importer", base::DIR_ROAMING_APP_DATA,
     L"Mozilla\\Firefox"},
};

base::FilePath RootFor(const BrowserSpec& spec) {
  base::FilePath base;
  if (!base::PathService::Get(spec.base_key, &base)) {
    return base::FilePath();
  }
  return base.Append(spec.relative_path);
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

std::vector<DetectedBrowser> DetectInstalledBrowsers() {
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
    const base::FilePath root = RootFor(spec);
    if (root.empty() || !base::DirectoryExists(root)) {
      continue;
    }
    found.push_back(DetectedBrowser{spec.id, spec.name, spec.import_kind, root});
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
