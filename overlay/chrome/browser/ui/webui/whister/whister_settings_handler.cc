// Copyright 2026 Whister Software

#include "chrome/browser/ui/webui/whister/whister_settings_handler.h"
#include <cmath>
#include <limits>
#include <vector>
#include <array>
#include <algorithm>
#include <string_view>

#include "content/public/browser/browser_context.h"
#include "content/public/browser/storage_partition.h"
#include "content/public/browser/web_contents.h"
#include "base/files/file_util.h"
#include "base/files/file.h"
#include "base/command_line.h"
#include "base/process/launch.h"

#include <string>
#include <utility>

#include "base/base64.h"
#include "base/functional/bind.h"
#include "base/files/file_path.h"
#include "base/containers/span.h"
#include "base/strings/utf_string_conversions.h"
#include "base/strings/string_number_conversions.h"
#include "base/strings/string_util.h"
#include "base/strings/string_split.h"
#include "base/time/time.h"
#include "base/version.h"
#include "base/version_info/version_info.h"
#include "chrome/browser/bookmarks/bookmark_model_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/browser/ui/search_engines/keyword_editor_controller.h"
#include "components/bookmarks/browser/bookmark_model.h"
#include "components/bookmarks/browser/bookmark_node.h"
#include "components/prefs/pref_service.h"
#include "crypto/secure_hash.h"
#include "crypto/ecdsa_utils.h"
#include "crypto/sign.h"
#include "components/search_engines/choice_made_location.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/template_url_service.h"
#include "content/public/browser/web_ui.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/external_install_info.h"
#include "extensions/common/extension.h"
#include "extensions/common/manifest.h"
#include "ui/base/page_transition_types.h"
#include "ui/base/window_open_disposition.h"
#include "url/gurl.h"
#include "v8/include/v8-version-string.h"
#include "services/network/public/cpp/resource_request.h"
#include "services/network/public/cpp/simple_url_loader.h"
#include "base/json/json_reader.h"
#include "base/strings/escape.h"
#include "net/traffic_annotation/network_traffic_annotation.h"

namespace whister {

    namespace {

    constexpr char kUpdateManifestUrl[] =
        "https://beta-updates.whisterbrowser.com/win/beta/manifest.json";
    constexpr char kUpdateHost[] = "beta-updates.whisterbrowser.com";
    constexpr char kUpdatePathPrefix[] = "/win/beta/WhisterSetup-";
    constexpr char kUpdatePathSuffix[] = ".exe";
    constexpr char kManifestPublicKeySpkiBase64[] =
        "MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEURSVw2L2KyL8VLH6Lm4E5H8b7b3B5hAMCMT6s3oJ0RxgqS6yk+J7U9wLh4yKxMrA9Xw3WK75F2Nvg5sBnla8IA==";
    constexpr int64_t kMaximumInstallerSize = 1024LL * 1024 * 1024;
    constexpr size_t kMaximumBookmarks = 12;
    constexpr char kWeatherLocationPref[] = "whister.weather.location";
    constexpr char kDynamicTabStripPref[] = "whister.dynamic_tab_strip";
    constexpr char kTopBarModePref[] = "whister.top_bar_mode";
    constexpr char kOpenMeteoGeocodingHost[] = "geocoding-api.open-meteo.com";
    constexpr char kOpenMeteoForecastHost[] = "api.open-meteo.com";

    bool IsValidSha256(std::string_view value) {
        return value.size() == 64 &&
               std::all_of(value.begin(), value.end(),
                           [](char character) {
                               return base::IsHexDigit(character);
                           });
    }

    bool VerifyManifestSignature(const base::DictValue& manifest,
                                 const base::DictValue& installer,
                                 const std::string& published_at,
                                 const std::string& signature) {
        const std::string* channel = manifest.FindString("channel");
        const std::string* version = manifest.FindString("version");
        const std::string* url = installer.FindString("url");
        const std::string* sha256 = installer.FindString("sha256");
        const std::optional<int> size = installer.FindInt("size");
        if (!channel || !version || !url || !sha256 || !size) {
            return false;
        }

        std::string public_key_bytes;
        if (!base::Base64Decode(kManifestPublicKeySpkiBase64,
                                &public_key_bytes)) {
            return false;
        }
        std::string signature_bytes;
        if (!base::Base64Decode(signature, &signature_bytes)) {
            return false;
        }
        const std::optional<crypto::keypair::PublicKey> public_key =
            crypto::keypair::PublicKey::FromSubjectPublicKeyInfo(
                base::as_byte_span(public_key_bytes));
        if (!public_key) {
            return false;
        }
        const std::optional<std::vector<uint8_t>> der_signature =
            crypto::ConvertEcdsaRawSignatureToDer(
                *public_key, base::as_byte_span(signature_bytes));
        if (!der_signature) {
            return false;
        }

        const std::string payload =
            "1\n" + *channel + "\n" + *version + "\n" + published_at + "\n" +
            *url + "\n" + *sha256 + "\n" + base::NumberToString(*size) + "\n";
        return crypto::sign::Verify(crypto::sign::ECDSA_SHA256, *public_key,
                                    base::as_byte_span(payload),
                                    base::as_byte_span(*der_signature));
    }

    void AppendBookmarks(const bookmarks::BookmarkNode* folder,
                         base::ListValue* output,
                         size_t depth = 0) {
        if (depth > 16) {
            return;
        }
        for (const auto& child : folder->children()) {
            if (output->size() >= kMaximumBookmarks) {
                return;
            }
            if (child->is_url()) {
                const GURL& url = child->url();
                if (!url.SchemeIsHTTPOrHTTPS()) {
                    continue;
                }
                base::DictValue bookmark;
                bookmark.Set("title", base::UTF16ToUTF8(child->GetTitle()));
                bookmark.Set("url", url.spec());
                output->Append(std::move(bookmark));
            } else {
                AppendBookmarks(child.get(), output, depth + 1);
            }
        }
    }

    std::optional<std::string> HashFileSha256(const base::FilePath& path) {
        base::File file(path, base::File::FLAG_OPEN | base::File::FLAG_READ);
        if (!file.IsValid()) {
            return std::nullopt;
        }

        auto hash = crypto::SecureHash::Create(crypto::SecureHash::SHA256);
        std::array<uint8_t, 64 * 1024> buffer;
        while (true) {
            const std::optional<size_t> bytes_read = file.ReadAtCurrentPos(buffer);
            if (!bytes_read.has_value()) {
                return std::nullopt;
            }
            if (*bytes_read == 0) {
                break;
            }
            hash->Update(base::span(buffer).first(*bytes_read));
        }

        std::array<uint8_t, 32> digest;
        hash->Finish(digest);
        return base::HexEncodeLower(digest);
    }

            enum class Type { kBool, kString, kInt };

        struct Setting {
            const char* key;
            Type type;
            int min = 0;
            int max = 0;
        };

        // Only prefs listed here can be touched from the page.
        constexpr Setting kSettings[] = {
            { "browser.show_home_button", Type::kBool },
            { "homepage_is_newtabpage", Type::kBool },
            { "homepage", Type::kString },
            { "session.restore_on_startup", Type::kInt, 1, 5 },
            { "enable_do_not_track", Type::kBool },
            { "search.suggest_enabled", Type::kBool },
            { "alternate_error_pages.enabled", Type::kBool },
            { "download.prompt_for_download", Type::kBool },
            { "download.open_pdf_in_system_reader", Type::kBool },
            { "browser.theme.color_scheme2", Type::kInt, 0, 2 },
            { "bookmark_bar.show_on_all_tabs", Type::kBool },
            { "webkit.webprefs.default_font_size", Type::kInt, 9, 40 },
            { "webkit.webprefs.default_fixed_font_size", Type::kInt, 9, 40 },
            { "webkit.webprefs.minimum_font_size", Type::kInt, 0, 24 },
            { "browser.enable_spellchecking", Type::kBool },
            { "translate.enabled", Type::kBool },
            { "autofill.profile_enabled", Type::kBool },
            { "autofill.credit_card_enabled", Type::kBool },
            { "credentials_enable_service", Type::kBool },
            { "safebrowsing.enabled", Type::kBool },
            { kDynamicTabStripPref, Type::kBool },
            { kTopBarModePref, Type::kInt, 0, 2 },
        };

        const Setting* FindSetting(const std::string& key) {
            for (const Setting& setting : kSettings) {
                if (key == setting.key) {
                    return &setting;
                }
            }
            return nullptr;
        }

    }  // namespace

    WhisterSettingsHandler::WhisterSettingsHandler() = default;
    WhisterSettingsHandler::~WhisterSettingsHandler() = default;

    void WhisterSettingsHandler::RegisterMessages() {
        web_ui()->RegisterMessageCallback(
            "getSettings",
            base::BindRepeating(&WhisterSettingsHandler::HandleGetSettings,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "setSetting",
            base::BindRepeating(&WhisterSettingsHandler::HandleSetSetting,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "getAboutInfo",
            base::BindRepeating(&WhisterSettingsHandler::HandleGetAboutInfo,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "getSearchEngines",
            base::BindRepeating(&WhisterSettingsHandler::HandleGetSearchEngines,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "setSearchEngine",
            base::BindRepeating(&WhisterSettingsHandler::HandleSetSearchEngine,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "searchWithEngine",
            base::BindRepeating(
                &WhisterSettingsHandler::HandleSearchWithEngine,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "navigateToUrl",
            base::BindRepeating(&WhisterSettingsHandler::HandleNavigateToUrl,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "checkWhisterUpdates",
            base::BindRepeating(&WhisterSettingsHandler::CheckForUpdates,
                base::Unretained(this)));

        web_ui()->RegisterMessageCallback(
            "downloadAndVerifyWhisterUpdate",
            base::BindRepeating(
                &WhisterSettingsHandler::DownloadAndVerifyUpdate,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "installVerifiedWhisterUpdate",
            base::BindRepeating(
                &WhisterSettingsHandler::InstallVerifiedUpdate,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "getBookmarks",
            base::BindRepeating(&WhisterSettingsHandler::HandleGetBookmarks,
                base::Unretained(this)));
        web_ui()->RegisterMessageCallback(
            "getWeather",
            base::BindRepeating(&WhisterSettingsHandler::HandleGetWeather,
                base::Unretained(this)));
    }

    void WhisterSettingsHandler::HandleNavigateToUrl(
        const base::ListValue& args) {
        if (args.size() != 1 || !args[0].is_string() ||
            args[0].GetString().size() > 4096) {
            return;
        }
        GURL url(args[0].GetString());
        const bool allowed_internal_page =
            (url.SchemeIs("chrome") &&
             (url.host() == "whister-settings" ||
              (url.host() == "settings" && url.path() == "/"))) ||
            (url.SchemeIs("chrome-extension") &&
             url.host() == "hoganoibjngfmjnnniladdmgmkkigmaj" &&
             url.path() == "/dashboard.html") ||
            (url.SchemeIs("whister") &&
             (url.host() == "settings" || url.host() == "newtab" ||
              url.host() == "setup" || url.host() == "whister-settings" ||
              url.host() == "whister-setup"));
        if (!url.is_valid() ||
            (!url.SchemeIsHTTPOrHTTPS() && !allowed_internal_page)) {
            return;
        }
        web_ui()->GetWebContents()->OpenURL(
            content::OpenURLParams::CreateBrowserInitiated(
                url, WindowOpenDisposition::kCurrentTab,
                ui::PAGE_TRANSITION_TYPED),
            /*navigation_handle_callback=*/{});
    }

    void WhisterSettingsHandler::HandleGetAboutInfo(const base::ListValue& args) {
        base::DictValue info;
        info.Set("chromium", std::string(version_info::GetVersionNumber()));
        info.Set("revision", std::string(version_info::GetLastChange()));
        info.Set("v8", std::string(V8_VERSION_STRING));
        info.Set("os", std::string(version_info::GetOSType()));
        info.Set("arch", sizeof(void*) == 8 ? "64-bit" : "32-bit");
        info.Set("build", version_info::IsOfficialBuild() ? "Official" : "Developer");
        info.Set("profile",
            Profile::FromWebUI(web_ui())->GetPath().AsUTF8Unsafe());
        web_ui()->CallJavascriptFunctionUnsafe("whisterSettings.onAbout", info);
    }

    void WhisterSettingsHandler::HandleGetSearchEngines(
        const base::ListValue& args) {
        SendSearchEngines();
    }

    void WhisterSettingsHandler::HandleSetSearchEngine(
        const base::ListValue& args) {
        if (args.size() != 1 || !args[0].is_int()) {
            return;
        }
        TemplateURLService* service =
            TemplateURLServiceFactory::GetForProfile(Profile::FromWebUI(web_ui()));
        if (service && service->loaded()) {
            if (!list_controller_) {
                list_controller_ = std::make_unique<KeywordEditorController>(
                    Profile::FromWebUI(web_ui()));
            }
            TemplateURL* engine = list_controller_->GetTemplateURL(TemplateURLID(static_cast<long long>(args[0].GetInt())));
            if (engine && list_controller_->CanMakeDefault(engine)) {
                list_controller_->MakeDefaultTemplateURL(
                    engine->id(), search_engines::ChoiceMadeLocation::kSearchSettings);
            }
        }
        SendSearchEngines();
    }

    void WhisterSettingsHandler::HandleSearchWithEngine(
        const base::ListValue& args) {
        if (args.size() != 2 || !args[0].is_int() || !args[1].is_string() ||
            args[1].GetString().empty() || args[1].GetString().size() > 2048) {
            return;
        }
        TemplateURLService* service =
            TemplateURLServiceFactory::GetForProfile(Profile::FromWebUI(web_ui()));
        if (!service || !service->loaded()) {
            return;
        }
        if (!list_controller_) {
            list_controller_ = std::make_unique<KeywordEditorController>(
                Profile::FromWebUI(web_ui()));
        }
        TemplateURL* engine = list_controller_->GetTemplateURL(
            TemplateURLID(static_cast<int64_t>(args[0].GetInt())));
        if (!engine || !service->ShowInDefaultList(engine)) {
            return;
        }
        TemplateURLRef::SearchTermsArgs search_terms_args(
            base::UTF8ToUTF16(args[1].GetString()));
        const GURL search_url(engine->url_ref().ReplaceSearchTerms(
            search_terms_args, service->search_terms_data()));
        if (!search_url.is_valid() || !search_url.SchemeIsHTTPOrHTTPS()) {
            return;
        }
        web_ui()->GetWebContents()->OpenURL(
            content::OpenURLParams::CreateBrowserInitiated(
                search_url, WindowOpenDisposition::kCurrentTab,
                ui::PAGE_TRANSITION_TYPED),
            /*navigation_handle_callback=*/{});
    }

    void WhisterSettingsHandler::SendSearchEngines() {
        TemplateURLService* service =
            TemplateURLServiceFactory::GetForProfile(Profile::FromWebUI(web_ui()));
        if (!service) {
            return;
        }
        if (!service->loaded()) {
            loaded_subscription_ = service->RegisterOnLoadedCallback(base::BindOnce(
                &WhisterSettingsHandler::SendSearchEngines, base::Unretained(this)));
            service->Load();
            return;
        }
        const TemplateURL* current = service->GetDefaultSearchProvider();
        base::ListValue engines;
        for (TemplateURL* engine : service->GetTemplateURLs()) {
            if (!service->ShowInDefaultList(engine)) {
                continue;
            }
            base::DictValue entry;
            entry.Set("id", static_cast<int>(engine->id().value()));
            entry.Set("keyword", base::UTF16ToUTF8(engine->keyword()));
            entry.Set("name", base::UTF16ToUTF8(engine->short_name()));
            entry.Set("selected", engine == current);
            engines.Append(std::move(entry));
        }
        web_ui()->CallJavascriptFunctionUnsafe("whisterSettings.onSearchEngines",
            engines);
    }

    void WhisterSettingsHandler::HandleGetSettings(const base::ListValue& args) {
        SendSettings();
    }

    void WhisterSettingsHandler::HandleSetSetting(const base::ListValue& args) {
        if (args.size() != 2 || !args[0].is_string()) {
            return;
        }
        const std::string& key = args[0].GetString();
        const Setting* setting = FindSetting(key);
        if (!setting) {
            return;
        }

        PrefService* prefs = Profile::FromWebUI(web_ui())->GetPrefs();
        const base::Value& value = args[1];
        switch (setting->type) {
        case Type::kBool:
            if (value.is_bool()) {
                prefs->SetBoolean(key, value.GetBool());
            }
            break;
        case Type::kString:
            if (value.is_string()) {
                GURL url(value.GetString());
                if (value.GetString().size() <= 2048 && url.is_valid() &&
                    url.SchemeIsHTTPOrHTTPS()) {
                    prefs->SetString(key, url.spec());
                }
            }
            break;
        case Type::kInt:
            if (value.is_int() && value.GetInt() >= setting->min &&
                value.GetInt() <= setting->max &&
                (key != "session.restore_on_startup" || value.GetInt() == 1 ||
                    value.GetInt() == 5)) {
                prefs->SetInteger(key, value.GetInt());
            }
            break;
        }
        // Echo the stored values so the page reverts rejected input.
        SendSettings();
    }

    void WhisterSettingsHandler::SendSettings() {
        PrefService* prefs = Profile::FromWebUI(web_ui())->GetPrefs();
        base::DictValue out;
        for (const Setting& setting : kSettings) {
            switch (setting.type) {
            case Type::kBool:
                out.Set(setting.key, prefs->GetBoolean(setting.key));
                break;
            case Type::kString:
                out.Set(setting.key, prefs->GetString(setting.key));
                break;
            case Type::kInt:
                out.Set(setting.key, prefs->GetInteger(setting.key));
                break;
            }
        }
        web_ui()->CallJavascriptFunctionUnsafe("whisterSettings.onSettings", out);
    }

    void WhisterSettingsHandler::HandleGetBookmarks(
        const base::ListValue& args) {
        AllowJavascript();
        bookmarks::BookmarkModel* model =
            BookmarkModelFactory::GetForBrowserContext(
                Profile::FromWebUI(web_ui()));
        if (!model) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onBookmarks",
                base::Value(base::ListValue()));
            return;
        }
        if (!model->loaded()) {
            bookmarks_request_pending_ = true;
            bookmark_model_observation_.Observe(model);
            return;
        }
        SendBookmarks();
    }

    void WhisterSettingsHandler::SendBookmarks() {
        bookmarks::BookmarkModel* model =
            BookmarkModelFactory::GetForBrowserContext(
                Profile::FromWebUI(web_ui()));
        base::ListValue bookmarks;
        if (model && model->loaded()) {
            AppendBookmarks(model->bookmark_bar_node(), &bookmarks);
            if (bookmarks.size() < kMaximumBookmarks) {
                AppendBookmarks(model->other_node(), &bookmarks);
            }
            if (bookmarks.size() < kMaximumBookmarks) {
                AppendBookmarks(model->mobile_node(), &bookmarks);
            }
            if (bookmarks.size() < kMaximumBookmarks &&
                model->account_bookmark_bar_node()) {
                AppendBookmarks(model->account_bookmark_bar_node(), &bookmarks);
            }
            if (bookmarks.size() < kMaximumBookmarks &&
                model->account_other_node()) {
                AppendBookmarks(model->account_other_node(), &bookmarks);
            }
            if (bookmarks.size() < kMaximumBookmarks &&
                model->account_mobile_node()) {
                AppendBookmarks(model->account_mobile_node(), &bookmarks);
            }
        }
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onBookmarks", bookmarks);
    }

    void WhisterSettingsHandler::HandleGetWeather(
        const base::ListValue& args) {
        if (args.size() != 1 || !args[0].is_dict()) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeather", base::Value("error"),
                base::Value("Invalid weather request."));
            return;
        }

        const base::DictValue& request = args[0].GetDict();
        const std::string* mode = request.FindString("mode");
        if (!mode || (*mode != "city" && *mode != "precise" &&
                      *mode != "saved")) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeather", base::Value("error"),
                base::Value("Choose a city or precise location."));
            return;
        }

        if (*mode == "saved") {
            const std::string saved =
                Profile::FromWebUI(web_ui())->GetPrefs()->GetString(
                    kWeatherLocationPref);
            const std::vector<std::string> parts = base::SplitString(
                saved, "|", base::TRIM_WHITESPACE, base::SPLIT_WANT_ALL);
            double saved_latitude = 0;
            double saved_longitude = 0;
            if (parts.size() != 3 ||
                !base::StringToDouble(parts[1], &saved_latitude) ||
                !base::StringToDouble(parts[2], &saved_longitude) ||
                !std::isfinite(saved_latitude) ||
                !std::isfinite(saved_longitude) || saved_latitude < -90 ||
                saved_latitude > 90 || saved_longitude < -180 ||
                saved_longitude > 180) {
                web_ui()->CallJavascriptFunctionUnsafe(
                    "whisterSettings.onWeather", base::Value("setup_required"),
                    base::Value("Choose a city or precise location."));
                return;
            }
            FetchWeather(saved_latitude, saved_longitude, parts[0]);
            return;
        }

        if (*mode == "city") {
            const std::string* city = request.FindString("city");
            const std::optional<double> selected_latitude =
                request.FindDouble("latitude");
            const std::optional<double> selected_longitude =
                request.FindDouble("longitude");
            const std::string* selected_name = request.FindString("location");
            if (selected_latitude && selected_longitude && selected_name &&
                !selected_name->empty() &&
                std::isfinite(*selected_latitude) &&
                std::isfinite(*selected_longitude) &&
                *selected_latitude >= -90 && *selected_latitude <= 90 &&
                *selected_longitude >= -180 && *selected_longitude <= 180) {
                FetchWeather(*selected_latitude, *selected_longitude,
                             *selected_name);
                return;
            }
            if (!city || city->empty() || city->size() > 120 ||
                city->find_first_of("\r\n") != std::string::npos) {
                web_ui()->CallJavascriptFunctionUnsafe(
                    "whisterSettings.onWeather", base::Value("error"),
                    base::Value("Enter a valid city name."));
                return;
            }
            const std::string encoded_city =
                base::EscapeQueryParamValue(*city, true);
            GURL url("https://" + std::string(kOpenMeteoGeocodingHost) +
                     "/v1/search?name=" + encoded_city +
                     "&count=5&language=en&format=json");
            auto resource_request = std::make_unique<network::ResourceRequest>();
            resource_request->url = url;
            resource_request->method = "GET";
            resource_request->credentials_mode =
                network::mojom::CredentialsMode::kOmit;
            resource_request->redirect_mode = network::mojom::RedirectMode::kError;
            weather_url_loader_ = network::SimpleURLLoader::Create(
                std::move(resource_request),
                net::DefineNetworkTrafficAnnotation("whister_weather_geocoding",
                    R"(
                      semantics {
                        sender: "Whister Browser Weather"
                        description: "Looks up coordinates for a city selected by the user."
                        trigger: "The user saves a city for the weather widget."
                        data: "The city name entered by the user."
                        destination: OTHER
                      }
                      policy {
                        cookies_allowed: NO
                        setting: "This request is initiated by the user."
                        policy_exception_justification: "Open-Meteo provides the selected weather service."
                      })"));
            weather_url_loader_->SetTimeoutDuration(base::Seconds(10));
            weather_url_loader_->DownloadToString(
                web_ui()
                    ->GetWebContents()
                    ->GetBrowserContext()
                    ->GetDefaultStoragePartition()
                    ->GetURLLoaderFactoryForBrowserProcess()
                    .get(),
                base::BindOnce(
                    &WhisterSettingsHandler::OnWeatherResponse,
                    base::Unretained(this),
                    std::numeric_limits<double>::quiet_NaN(),
                    std::numeric_limits<double>::quiet_NaN(), *city),
                64 * 1024);
            return;
        }

        const std::optional<double> request_latitude =
            request.FindDouble("latitude");
        const std::optional<double> request_longitude =
            request.FindDouble("longitude");
        if (!request_latitude || !request_longitude ||
            !std::isfinite(*request_latitude) ||
            !std::isfinite(*request_longitude) ||
            *request_latitude < -90 || *request_latitude > 90 ||
            *request_longitude < -180 || *request_longitude > 180) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeather", base::Value("error"),
                base::Value("Precise location was not available."));
            return;
        }
        FetchWeather(*request_latitude, *request_longitude, "Precise location");
    }

    void WhisterSettingsHandler::FetchWeather(
        double latitude,
        double longitude,
        const std::string& location_name) {
        GURL url(
            "https://" + std::string(kOpenMeteoForecastHost) +
            "/v1/forecast?latitude=" + base::NumberToString(latitude) +
            "&longitude=" + base::NumberToString(longitude) +
            "&current=temperature_2m,weather_code&daily=weather_code,"
            "temperature_2m_max,temperature_2m_min&forecast_days=5"
            "&timezone=auto");
        auto resource_request = std::make_unique<network::ResourceRequest>();
        resource_request->url = url;
        resource_request->method = "GET";
        resource_request->credentials_mode =
            network::mojom::CredentialsMode::kOmit;
        resource_request->redirect_mode = network::mojom::RedirectMode::kError;
        weather_url_loader_ = network::SimpleURLLoader::Create(
            std::move(resource_request),
            net::DefineNetworkTrafficAnnotation("whister_weather_forecast",
                R"(
                  semantics {
                    sender: "Whister Browser Weather"
                    description: "Retrieves current weather for the selected location."
                    trigger: "The user saves or refreshes the weather widget."
                    data: "The selected location coordinates."
                    destination: OTHER
                  }
                  policy {
                    cookies_allowed: NO
                    setting: "This request is initiated by the user."
                    policy_exception_justification: "Open-Meteo provides the selected weather service."
                  })"));
        weather_url_loader_->SetTimeoutDuration(base::Seconds(10));
        weather_url_loader_->DownloadToString(
            web_ui()
                ->GetWebContents()
                ->GetBrowserContext()
                ->GetDefaultStoragePartition()
                ->GetURLLoaderFactoryForBrowserProcess()
                .get(),
            base::BindOnce(&WhisterSettingsHandler::OnWeatherResponse,
                           base::Unretained(this), latitude, longitude,
                           location_name),
            64 * 1024);
    }

    void WhisterSettingsHandler::OnWeatherResponse(
        double latitude,
        double longitude,
        std::string location_name,
        std::optional<std::string> response_body) {
        if (!response_body) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeather", base::Value("error"),
                base::Value("Weather service timed out or was unavailable."));
            return;
        }

        std::optional<base::Value> parsed =
            base::JSONReader::Read(*response_body, 0);
        const base::DictValue* response = parsed ? parsed->GetIfDict() : nullptr;
        if (std::isnan(latitude) && std::isnan(longitude)) {
            const base::ListValue* results =
                response ? response->FindList("results") : nullptr;
            if (!results || results->empty()) {
                web_ui()->CallJavascriptFunctionUnsafe(
                    "whisterSettings.onWeather", base::Value("error"),
                    base::Value("City not found."));
                return;
            }
            base::ListValue candidates;
            for (const base::Value& result : *results) {
                const base::DictValue* candidate = result.GetIfDict();
                const std::optional<double> candidate_latitude =
                    candidate ? candidate->FindDouble("latitude") : std::nullopt;
                const std::optional<double> candidate_longitude =
                    candidate ? candidate->FindDouble("longitude") : std::nullopt;
                const std::string* candidate_name =
                    candidate ? candidate->FindString("name") : nullptr;
                if (!candidate_latitude || !candidate_longitude ||
                    !candidate_name || candidate_name->empty()) {
                    continue;
                }
                base::DictValue item;
                item.Set("name", *candidate_name);
                item.Set("latitude", *candidate_latitude);
                item.Set("longitude", *candidate_longitude);
                item.Set("region",
                         candidate->FindString("admin1")
                             ? *candidate->FindString("admin1")
                             : std::string());
                item.Set("country",
                         candidate->FindString("country")
                             ? *candidate->FindString("country")
                             : std::string());
                candidates.Append(std::move(item));
            }
            if (candidates.empty()) {
                web_ui()->CallJavascriptFunctionUnsafe(
                    "whisterSettings.onWeather", base::Value("error"),
                    base::Value("City not found."));
                return;
            }
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeatherCandidates", candidates);
            return;
        }

        const base::DictValue* current =
            response ? response->FindDict("current") : nullptr;
        const base::DictValue* daily =
            response ? response->FindDict("daily") : nullptr;
        const std::optional<double> temperature =
            current ? current->FindDouble("temperature_2m") : std::nullopt;
        const std::optional<int> weather_code =
            current ? current->FindInt("weather_code") : std::nullopt;
        if (!temperature || !weather_code) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onWeather", base::Value("error"),
                base::Value("Weather data was incomplete."));
            return;
        }

        base::ListValue forecast;
        const base::ListValue* dates =
            daily ? daily->FindList("time") : nullptr;
        const base::ListValue* max_temperatures =
            daily ? daily->FindList("temperature_2m_max") : nullptr;
        const base::ListValue* min_temperatures =
            daily ? daily->FindList("temperature_2m_min") : nullptr;
        const base::ListValue* daily_codes =
            daily ? daily->FindList("weather_code") : nullptr;
        if (dates && max_temperatures && min_temperatures && daily_codes &&
            dates->size() == max_temperatures->size() &&
            dates->size() == min_temperatures->size() &&
            dates->size() == daily_codes->size()) {
            for (size_t index = 0; index < dates->size(); ++index) {
                const std::string* date = (*dates)[index].GetIfString();
                const std::optional<double> maximum =
                    (*max_temperatures)[index].GetIfDouble();
                const std::optional<double> minimum =
                    (*min_temperatures)[index].GetIfDouble();
                const std::optional<int> code =
                    (*daily_codes)[index].GetIfInt();
                if (!date || !maximum || !minimum || !code) {
                    continue;
                }
                base::DictValue day;
                day.Set("date", *date);
                day.Set("max", *maximum);
                day.Set("min", *minimum);
                day.Set("code", *code);
                forecast.Append(std::move(day));
            }
        }

        Profile::FromWebUI(web_ui())->GetPrefs()->SetString(
            kWeatherLocationPref,
            location_name + "|" + base::NumberToString(latitude) + "|" +
                base::NumberToString(longitude));
        base::DictValue weather;
        weather.Set("location", location_name);
        weather.Set("temperature", *temperature);
        weather.Set("code", *weather_code);
        weather.Set("forecast", std::move(forecast));
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onWeather", base::Value("ok"), weather);
    }

    void WhisterSettingsHandler::BookmarkModelLoaded(bool ids_reassigned) {
        if (!bookmarks_request_pending_) {
            return;
        }
        bookmarks_request_pending_ = false;
        bookmark_model_observation_.Reset();
        SendBookmarks();
    }

    void WhisterSettingsHandler::OnJavascriptDisallowed() {
        bookmarks_request_pending_ = false;
        bookmark_model_observation_.Reset();
        weather_url_loader_.reset();
    }

    void WhisterSettingsHandler::CheckForUpdates(
        const base::ListValue& args) {
        available_update_.reset();
        if (!verified_installer_path_.empty()) {
            base::DeleteFile(verified_installer_path_);
        }
        verified_installer_path_ = base::FilePath();
        auto request = std::make_unique<network::ResourceRequest>();
        request->url = GURL(kUpdateManifestUrl);
        request->method = "GET";
        request->credentials_mode = network::mojom::CredentialsMode::kOmit;
        request->redirect_mode = network::mojom::RedirectMode::kError;

        url_loader_ = network::SimpleURLLoader::Create(
            std::move(request),
            net::DefineNetworkTrafficAnnotation("whister_update_manifest", R"(
              semantics {
                sender: "Whister Browser Update Check"
                description: "Checks the beta update manifest for a newer release."
                trigger: "The user selects Check for updates in Whister Settings."
                data: "No user data. The request retrieves public release metadata."
                destination: OTHER
              }
              policy {
                cookies_allowed: NO
                setting: "This request is initiated by the user."
                policy_exception_justification: "The beta update manifest is hosted by Whister."
              })"));
        url_loader_->DownloadToString(
            web_ui()
                ->GetWebContents()
                ->GetBrowserContext()
                ->GetDefaultStoragePartition()
                ->GetURLLoaderFactoryForBrowserProcess()
                .get(),
            base::BindOnce(&WhisterSettingsHandler::OnUpdateManifestDownloaded,
                           base::Unretained(this)),
            64 * 1024);
    }

    void WhisterSettingsHandler::OnUpdateManifestDownloaded(
        std::optional<std::string> response_body) {
        if (!response_body) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateCheckResult",
                base::Value("error"), base::Value(""), base::Value(""),
                base::Value(""), base::Value(0));
            return;
        }

        std::optional<base::Value> parsed =
            base::JSONReader::Read(*response_body, 0);
        const base::DictValue* manifest =
            parsed ? parsed->GetIfDict() : nullptr;
        const base::DictValue* installer =
            manifest ? manifest->FindDict("installer") : nullptr;
        const std::string* channel =
            manifest ? manifest->FindString("channel") : nullptr;
        const std::string* version =
            manifest ? manifest->FindString("version") : nullptr;
        const std::string* published_at =
            manifest ? manifest->FindString("publishedAt") : nullptr;
        const std::string* signature =
            manifest ? manifest->FindString("signature") : nullptr;
        const std::string* url =
            installer ? installer->FindString("url") : nullptr;
        const std::string* sha256 =
            installer ? installer->FindString("sha256") : nullptr;
        const std::optional<int> size =
            installer ? installer->FindInt("size") : std::nullopt;
        const std::optional<int> schema_version =
            manifest ? manifest->FindInt("schemaVersion") : std::nullopt;

        GURL installer_url(url ? *url : std::string());
        const base::Version latest_version(version ? *version : std::string());
        const base::Version current_version(version_info::GetVersionNumber());
        if (!manifest || !installer || !channel || *channel != "beta" ||
            !schema_version || *schema_version != 1 || !version ||
            !latest_version.IsValid() || !current_version.IsValid() || !url ||
            !installer_url.SchemeIs("https") ||
            installer_url.host() != kUpdateHost || !sha256 ||
            !IsValidSha256(*sha256) || !size || *size <= 0 ||
            *size > kMaximumInstallerSize ||
            installer_url.path() !=
                kUpdatePathPrefix + *version + kUpdatePathSuffix ||
            !published_at || published_at->empty() || !signature ||
            signature->empty() ||
            !VerifyManifestSignature(*manifest, *installer, *published_at,
                                     *signature)) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateCheckResult",
                base::Value("error"), base::Value(""), base::Value(""),
                base::Value(""), base::Value(0));
            return;
        }

        const bool update_available =
            latest_version.CompareTo(current_version) > 0;
        if (update_available) {
            available_update_ = UpdateInfo{*version, *url,
                                           base::ToLowerASCII(*sha256), *size};
        }
        const char* status =
            update_available ? "update_available" : "up_to_date";
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onUpdateCheckResult", base::Value(status),
            base::Value(*version), base::Value(*url),
            base::Value(base::ToLowerASCII(*sha256)), base::Value(*size));
    }

    void WhisterSettingsHandler::DownloadAndVerifyUpdate(
        const base::ListValue& args) {
        if (!available_update_) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("error"), base::Value(""), base::Value(""));
            return;
        }

        base::FilePath temp_dir;
        if (!base::GetTempDir(&temp_dir)) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("error"), base::Value(""), base::Value(""));
            return;
        }
        const base::FilePath installer_path = temp_dir.AppendASCII(
            "WhisterSetup-" + available_update_->version + ".exe");
        base::DeleteFile(installer_path);

        auto request = std::make_unique<network::ResourceRequest>();
        request->url = GURL(available_update_->url);
        request->method = "GET";
        request->credentials_mode = network::mojom::CredentialsMode::kOmit;
        request->redirect_mode = network::mojom::RedirectMode::kError;
        url_loader_ = network::SimpleURLLoader::Create(
            std::move(request),
            net::DefineNetworkTrafficAnnotation("whister_verified_installer", R"(
              semantics {
                sender: "Whister Browser Update Download"
                description: "Downloads a release selected by the user for SHA-256 verification."
                trigger: "The user selects Download and verify in Whister Settings."
                data: "No user data. The request downloads the public installer."
                destination: OTHER
              }
              policy {
                cookies_allowed: NO
                setting: "This download is initiated by the user."
                policy_exception_justification: "The beta installer is hosted by Whister."
              })"));
        url_loader_->DownloadToFile(
            web_ui()
                ->GetWebContents()
                ->GetBrowserContext()
                ->GetDefaultStoragePartition()
                ->GetURLLoaderFactoryForBrowserProcess()
                .get(),
            base::BindOnce(&WhisterSettingsHandler::OnUpdateDownloaded,
                           base::Unretained(this), installer_path),
            installer_path, available_update_->size);
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onUpdateDownloadResult",
            base::Value("downloading"), base::Value(""), base::Value(""));
    }

    void WhisterSettingsHandler::OnUpdateDownloaded(
        const base::FilePath& path,
        base::FilePath output_path) {
        if (!available_update_ || output_path.empty() ||
            output_path != path ||
            base::GetFileSize(path) != available_update_->size) {
            base::DeleteFile(path);
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("error"), base::Value(""), base::Value(""));
            return;
        }

        const std::optional<std::string> hash = HashFileSha256(path);
        if (!hash || *hash != available_update_->sha256) {
            base::DeleteFile(path);
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("checksum_mismatch"), base::Value(""),
                base::Value(available_update_->sha256));
            return;
        }

        verified_installer_path_ = path;
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onUpdateDownloadResult",
            base::Value("verified"), base::Value(available_update_->version),
            base::Value(*hash));
    }

    void WhisterSettingsHandler::InstallVerifiedUpdate(
        const base::ListValue& args) {
        if (!available_update_ || verified_installer_path_.empty() ||
            base::GetFileSize(verified_installer_path_) !=
                available_update_->size) {
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("error"), base::Value(""), base::Value(""));
            return;
        }
        const std::optional<std::string> hash =
            HashFileSha256(verified_installer_path_);
        if (!hash || *hash != available_update_->sha256) {
            base::DeleteFile(verified_installer_path_);
            verified_installer_path_.clear();
            web_ui()->CallJavascriptFunctionUnsafe(
                "whisterSettings.onUpdateDownloadResult",
                base::Value("checksum_mismatch"), base::Value(""),
                base::Value(available_update_->sha256));
            return;
        }

        base::LaunchOptions options;
        options.start_hidden = false;
        base::CommandLine command(verified_installer_path_);
        command.AppendArg("/S");
        command.AppendArg("--quiet");
        const base::Process process = base::LaunchProcess(command, options);
        web_ui()->CallJavascriptFunctionUnsafe(
            "whisterSettings.onUpdateDownloadResult",
            base::Value(process.IsValid() ? "installer_started" : "error"),
            base::Value(available_update_->version),
            base::Value(*hash));
    }







}  // namespace whister
