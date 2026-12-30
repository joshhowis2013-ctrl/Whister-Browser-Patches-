#ifndef CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BANGS_H_
#define CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BANGS_H_

#include <string>
#include <vector>

#include "base/files/file_path.h"
#include "base/values.h"

namespace whister {

inline constexpr char kBangsDirectoryUrl[] =
    "https://raw.githubusercontent.com/joshhowis2013-ctrl/"
    "whister-bangs-directory/main/bangs.json";
inline constexpr size_t kMaximumBangsDownloadBytes = 3 * 1024 * 1024;
// Recorded from the public bangs directory for this build. Setup reads this
// locally when the user has not updated the directory.
inline constexpr int kRecordedBangCount = 9973;

struct BangEntry {
  std::string bang;
  std::string name;
  std::string url;
};

base::FilePath BangsStorePath(const base::FilePath& profile_path);

// Parses and sanitizes the directory JSON. Keeps only bangs whose template can
// be used as an https URL with a {{{s}}} placeholder. http templates are
// rewritten to https. javascript:, data:, and other schemes are dropped.
bool ParseAndValidateBangsJson(const std::string& json,
                               std::vector<BangEntry>* bangs,
                               std::string* error);

bool WriteBangsStore(const base::FilePath& path,
                     const std::vector<BangEntry>& bangs);

bool ReadBangsStore(const base::FilePath& path, std::vector<BangEntry>* bangs);

std::string BangsToStoreJson(const std::vector<BangEntry>& bangs);

}  // namespace whister

#endif  // CHROME_BROWSER_UI_WEBUI_WHISTER_WHISTER_BANGS_H_
