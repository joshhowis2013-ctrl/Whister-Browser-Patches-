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
  // bookmarks: Whister can copy Chromium-format bookmarks after the user asks.
  // importer: open Whister's built-in import page.
  std::string import_kind;
  base::FilePath profile_root;
};

// Checks known profile folders only. Does not read bookmarks, history, or
// passwords.
std::vector<DetectedBrowser> DetectInstalledBrowsers();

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
