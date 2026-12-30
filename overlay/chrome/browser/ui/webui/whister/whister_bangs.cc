#include "chrome/browser/ui/webui/whister/whister_bangs.h"

#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "base/files/file_util.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/strings/string_util.h"
#include "url/gurl.h"

namespace whister {
namespace {

constexpr size_t kMaximumBangCount = 20000;
constexpr size_t kMaximumBangLength = 32;
constexpr size_t kMaximumNameLength = 120;
constexpr size_t kMaximumUrlLength = 2048;

bool IsSafeBangToken(std::string_view bang) {
  if (bang.size() < 2 || bang.size() > kMaximumBangLength || bang[0] != '!') {
    return false;
  }
  for (char c : bang.substr(1)) {
    const bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                    (c >= '0' && c <= '9') || c == '.' || c == '_' || c == '-';
    if (!ok) {
      return false;
    }
  }
  return true;
}

std::optional<std::string> SanitizeTemplate(std::string url) {
  base::TrimWhitespaceASCII(url, base::TRIM_ALL, &url);
  if (url.size() > kMaximumUrlLength || url.find("{{{s}}}") == std::string::npos) {
    return std::nullopt;
  }
  if (base::StartsWith(url, "http://", base::CompareCase::INSENSITIVE_ASCII)) {
    url.replace(0, 4, "https");
  }
  if (!base::StartsWith(url, "https://", base::CompareCase::INSENSITIVE_ASCII)) {
    return std::nullopt;
  }
  std::string probe = url;
  const size_t placeholder = probe.find("{{{s}}}");
  probe.replace(placeholder, 7, "query");
  GURL parsed(probe);
  if (!parsed.is_valid() || !parsed.SchemeIs("https") || parsed.host().empty()) {
    return std::nullopt;
  }
  if (parsed.has_username() || parsed.has_password()) {
    return std::nullopt;
  }
  return url;
}

}  // namespace

base::FilePath BangsStorePath(const base::FilePath& profile_path) {
  return profile_path.Append(FILE_PATH_LITERAL("Whister Bangs.json"));
}

bool ParseAndValidateBangsJson(const std::string& json,
                               std::vector<BangEntry>* bangs,
                               std::string* error) {
  if (!bangs) {
    return false;
  }
  bangs->clear();
  if (json.size() > kMaximumBangsDownloadBytes) {
    if (error) {
      *error = "The bangs directory is larger than expected.";
    }
    return false;
  }
  std::optional<base::Value> parsed = base::JSONReader::Read(json, 0);
  if (!parsed || !parsed->is_list()) {
    if (error) {
      *error = "The bangs directory could not be read.";
    }
    return false;
  }
  for (const base::Value& item : parsed->GetList()) {
    if (!item.is_dict() || bangs->size() >= kMaximumBangCount) {
      continue;
    }
    const base::DictValue& dict = item.GetDict();
    const std::string* bang = dict.FindString("bang");
    const std::string* name = dict.FindString("name");
    const std::string* url = dict.FindString("url");
    if (!bang || !url || !IsSafeBangToken(*bang)) {
      continue;
    }
    std::optional<std::string> safe = SanitizeTemplate(*url);
    if (!safe) {
      continue;
    }
    BangEntry entry;
    entry.bang = base::ToLowerASCII(*bang);
    entry.name = name ? name->substr(0, kMaximumNameLength) : entry.bang;
    entry.url = *safe;
    bangs->push_back(std::move(entry));
  }
  if (bangs->empty()) {
    if (error) {
      *error = "No usable https bangs were found in the directory.";
    }
    return false;
  }
  return true;
}

std::string BangsToStoreJson(const std::vector<BangEntry>& bangs) {
  base::ListValue list;
  for (const BangEntry& bang : bangs) {
    base::DictValue entry;
    entry.Set("bang", bang.bang);
    entry.Set("name", bang.name);
    entry.Set("url", bang.url);
    list.Append(std::move(entry));
  }
  std::string json;
  base::JSONWriter::Write(list, &json);
  return json;
}

bool WriteBangsStore(const base::FilePath& path,
                     const std::vector<BangEntry>& bangs) {
  const std::string json = BangsToStoreJson(bangs);
  return !json.empty() && base::WriteFile(path, json);
}

bool ReadBangsStore(const base::FilePath& path, std::vector<BangEntry>* bangs) {
  std::string json;
  if (!base::ReadFileToString(path, &json)) {
    return false;
  }
  return ParseAndValidateBangsJson(json, bangs, nullptr);
}

}  // namespace whister
