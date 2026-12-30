#ifndef CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BROWSER_IMPORT_H_
#define CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BROWSER_IMPORT_H_

#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/values.h"

namespace bookmarks {
class BookmarkModel;
}

namespace whister {

struct DetectedBrowser {
  std::string id;
  std::string name;
  // bookmarks: Chromium's importer does not support this browser, so Whister
  // copies Chromium-format bookmarks after the user asks.
  // importer: open Whister's built-in import page. Chromium supports Firefox
  // and Microsoft Edge here.
  std::string import_kind;
  base::FilePath profile_root;
  // Windows executable used to read the installed browser's own icon.
  base::FilePath executable_path;
  // PNG data URL extracted from executable_path. Empty when the icon cannot
  // be read; setup then falls back to the bundled SVG logo.
  std::string icon_data_url;
};

// Lists a browser only when its profile folder exists and the executable or
// Windows App Paths registration is present. Does not read bookmarks, history,
// or passwords.
// |own_user_data_dir| is the running browser's user data directory. A matching
// folder is never listed, including the unbranded Chromium default
// %LOCALAPPDATA%\Chromium\User Data.
std::vector<DetectedBrowser> DetectInstalledBrowsers(
    const base::FilePath& own_user_data_dir);

base::ListValue DetectedBrowsersToValue(
    const std::vector<DetectedBrowser>& browsers);

// Finds and reads the browser's Bookmarks file. Call only after the user
// chooses to import. Returns false if no bookmarks file can be read.
bool ReadChromiumBookmarksJson(const DetectedBrowser& browser, std::string* json);

// Adds bookmarks from Chromium-format JSON under a folder named for the browser.
// Returns the number of bookmarks added, or -1 if the JSON could not be read.
int ImportChromiumBookmarksJson(bookmarks::BookmarkModel* model,
                                const std::string& browser_name,
                                const std::string& json);

const DetectedBrowser* FindDetectedBrowser(
    const std::vector<DetectedBrowser>& browsers,
    const std::string& id);

}  // namespace whister

#endif  // CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BROWSER_IMPORT_H_
