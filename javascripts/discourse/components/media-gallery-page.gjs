// javascripts/discourse/components/media-gallery-page.js
import Component from "@glimmer/component";
import { tracked } from "@glimmer/tracking";
import { action } from "@ember/object";
import { htmlSafe } from "@ember/template";
import { service } from "@ember/service";
import { concat, fn } from "@ember/helper";
import { on } from "@ember/modifier";
import didInsert from "@ember/render-modifiers/modifiers/did-insert";
import didUpdate from "@ember/render-modifiers/modifiers/did-update";
import icon from "discourse/helpers/d-icon";
import { i18n } from "discourse-i18n";
import { and, eq, gt, not, or } from "truth-helpers";
import { ajax } from "discourse/lib/ajax";
import { iconNode } from "discourse-common/lib/icon-library";
import I18n from "I18n";

function normalizeListSetting(raw) {
  if (raw == null) return [];
  if (Array.isArray(raw)) return raw.map((x) => String(x).trim()).filter(Boolean);

  const str = String(raw);
  return str
    .split(/[\|\n,]/g)
    .map((t) => t.trim())
    .filter(Boolean);
}

function normalizeSafeLinkUrl(raw) {
  const str = String(raw || "").trim();
  if (!str) return null;

  // Site settings are admin-controlled, but still only render normal http(s)
  // links or same-site paths. Reject javascript:, data:, protocol-relative URLs,
  // and control characters before binding to href.
  if (/[\u0000-\u001F\u007F]/.test(str)) return null;
  if (str.startsWith("/") && !str.startsWith("//")) return str;

  try {
    const base = typeof window !== "undefined" ? window.location.origin : "https://example.invalid";
    const url = new URL(str, base);
    if (url.protocol === "http:" || url.protocol === "https:") {
      return url.href;
    }
  } catch {
    // ignore invalid URLs
  }

  return null;
}


function normalizeSameSitePath(raw, fallback = "/media-library") {
  const str = String(raw || "").trim();
  if (!str) return fallback;
  if (/[\u0000-\u001F\u007F]/.test(str)) return fallback;
  if (!str.startsWith("/") || str.startsWith("//")) return fallback;
  if (str.includes("?") || str.includes("#")) return fallback;

  const normalized = str.replace(/\/+$/, "");
  return normalized || fallback;
}

function normalizeAbsoluteHttpUrl(raw) {
  const str = String(raw || "").trim();
  if (!str || /[\u0000-\u001F\u007F]/.test(str)) return null;

  try {
    const url = new URL(str);
    if (url.protocol === "https:" || url.protocol === "http:") {
      return url.href;
    }
  } catch {
    // ignore invalid or relative script URLs
  }

  return null;
}

function hlsScriptUrlAllowed(rawUrl, rawAllowedPrefixes) {
  const url = normalizeAbsoluteHttpUrl(rawUrl);
  if (!url) return false;

  const prefixes = normalizeListSetting(rawAllowedPrefixes)
    .map((prefix) => normalizeAbsoluteHttpUrl(prefix) || String(prefix || "").trim())
    .filter(Boolean);

  if (!prefixes.length) return false;

  return prefixes.some((prefix) => url.startsWith(prefix));
}

function hlsScriptCandidates(primaryUrl, fallbackUrls) {
  const candidates = [];
  const add = (value) => {
    const normalized = normalizeAbsoluteHttpUrl(value);
    if (!normalized || candidates.includes(normalized)) return;
    candidates.push(normalized);
  };

  add(primaryUrl);
  normalizeListSetting(fallbackUrls).forEach(add);
  return candidates;
}

function normalizeHlsScriptIntegrity(raw) {
  const value = String(raw || "").trim();
  if (!value) return "";
  if (/[\u0000-\u001F\u007F]/.test(value)) return null;

  const tokens = value.split(/\s+/g).filter(Boolean);
  if (!tokens.length) return "";

  const valid = tokens.every((token) =>
    /^(?:sha256|sha384|sha512)-[A-Za-z0-9+/]+={0,2}$/.test(token)
  );

  return valid ? tokens.join(" ") : null;
}

function mediaGalleryDebugLog(enabled, ...args) {
  if (!enabled) return;
  try {
    // eslint-disable-next-line no-console
    console.debug("[media-gallery]", ...args);
  } catch {
    // ignore
  }
}

function normalizeNoticeText(raw, { maxLength = 600 } = {}) {
  let text = String(raw || "");
  text = text.replace(/<[^>]*>/g, "");
  text = text.replace(/[\u0000-\u001F\u007F]/g, " ");
  text = text.replace(/\s+/g, " ").trim();

  if (maxLength > 0 && text.length > maxLength) {
    text = text.slice(0, maxLength).trim();
  }

  return text;
}

function settingEnabled(value, defaultValue = true) {
  if (value == null) return defaultValue;
  if (typeof value === "string") {
    const normalized = value.trim().toLowerCase();
    if (["false", "0", "off", "no"].includes(normalized)) return false;
    if (["true", "1", "on", "yes"].includes(normalized)) return true;
  }
  return value !== false;
}

function noticeBodyParts(body, linkText) {
  const text = normalizeNoticeText(body, { maxLength: MAX_LIBRARY_NOTICE_BODY_LENGTH });
  const safeLinkText = normalizeNoticeText(linkText, { maxLength: MAX_LIBRARY_NOTICE_LINK_TEXT_LENGTH }) || DEFAULT_LIBRARY_NOTICE_LINK_TEXT;

  if (!text) {
    return { before: "", after: "", linkText: safeLinkText, inline: false };
  }

  const placeholder = "{guidelines_link}";
  const placeholderIndex = text.indexOf(placeholder);
  if (placeholderIndex >= 0) {
    return {
      before: text.slice(0, placeholderIndex),
      after: text.slice(placeholderIndex + placeholder.length),
      linkText: safeLinkText,
      inline: true,
    };
  }

  const lowerText = text.toLowerCase();
  const lowerLinkText = safeLinkText.toLowerCase();
  const linkTextIndex = lowerText.indexOf(lowerLinkText);
  if (linkTextIndex >= 0) {
    return {
      before: text.slice(0, linkTextIndex),
      after: text.slice(linkTextIndex + safeLinkText.length),
      linkText: text.slice(linkTextIndex, linkTextIndex + safeLinkText.length),
      inline: true,
    };
  }

  return { before: text, after: "", linkText: safeLinkText, inline: false };
}

function stripExt(filename) {
  return filename?.replace(/\.[^/.]+$/, "") || filename;
}

const MAX_TITLE_LENGTH = 200;
const MAX_DESCRIPTION_LENGTH = 4000;
const MAX_TAG_LENGTH = 40;
const MAX_SEARCH_LENGTH = 200;
const UPLOADER_SUGGEST_MIN_LENGTH = 2;
const UPLOADER_SUGGEST_LIMIT = 10;
const MAX_USERNAME_FILTER_LENGTH = 60;
const MAX_LIBRARY_NOTICE_TITLE_LENGTH = 160;
const MAX_LIBRARY_NOTICE_BODY_LENGTH = 600;
const MAX_LIBRARY_NOTICE_LINK_TEXT_LENGTH = 80;
const MAX_ACCESS_MESSAGE_TITLE_LENGTH = 160;
const MAX_ACCESS_MESSAGE_BODY_LENGTH = 700;
const DEFAULT_COMMENTS_PAGE_SIZE = 20;
const DEFAULT_COMMENT_MAX_LENGTH = 1000;
const DEFAULT_COMMENT_EDIT_WINDOW_MINUTES = 15;

const DEFAULT_SORT_BY = "newest";
const SORT_VALUES = ["newest", "oldest", "title_asc", "title_desc", "most_liked", "most_viewed", "most_commented"];
const MEDIA_TYPE_FILTER_VALUES = ["", "image", "video", "audio"];
const GENDER_FILTER_VALUES = ["", "male", "female", "both", "non_binary", "objects", "other"];
const STATUS_FILTER_VALUES = ["", "queued", "processing", "ready", "failed"];
const REPORT_REASON_FALLBACKS = [
  { id: "copyright", label: "Copyright or ownership issue" },
  { id: "personal_info", label: "Personal or private information" },
  { id: "illegal", label: "Illegal or prohibited content" },
  { id: "inappropriate", label: "Inappropriate content" },
  { id: "rule_violation", label: "Media guideline violation" },
  { id: "other", label: "Other" },
];
const COMMENT_REPORT_REASON_FALLBACKS = [
  { id: "harassment", label: "Harassment or abuse" },
  { id: "personal_info", label: "Personal or private information" },
  { id: "illegal", label: "Illegal or prohibited content" },
  { id: "spam", label: "Spam or unwanted content" },
  { id: "rule_violation", label: "Comment guideline violation" },
  { id: "other", label: "Other" },
];
const PER_PAGE_VALUES = [20, 30, 40];

const DEFAULT_LIBRARY_NOTICE_TITLE = "Use this media library responsibly.";
const DEFAULT_LIBRARY_NOTICE_BODY =
  "Please review and follow the {guidelines_link}. Content may include visible or invisible watermarking.";
const DEFAULT_LIBRARY_NOTICE_LINK_TEXT = "media guidelines";

const DEFAULT_VIEW_RESTRICTED_TITLE = "Media access is limited.";
const DEFAULT_VIEW_RESTRICTED_MESSAGE =
  "You can open this page, but media items are currently available only to: {groups}. Please contact staff if you need access.";
const DEFAULT_VIEW_RESTRICTED_NO_GROUPS_MESSAGE =
  "You can open this page, but media items are not available for your account. Please contact staff if you need access.";

const DEFAULT_UPLOAD_RESTRICTED_TITLE = "Upload access is limited.";
const DEFAULT_UPLOAD_RESTRICTED_MESSAGE =
  "Uploading to the media library is currently available only to: {groups}. Please contact staff if you need upload access.";
const DEFAULT_UPLOAD_RESTRICTED_NO_GROUPS_MESSAGE =
  "Uploading to the media library is not available for your account. Please contact staff if you need upload access.";

const DEFAULT_BLOCKED_VIEW_TITLE = "Media access has been restricted.";
const DEFAULT_BLOCKED_VIEW_MESSAGE =
  "Your access to the media library has been restricted by staff. Please contact staff if you have questions or think this is a mistake.";
const DEFAULT_BLOCKED_UPLOAD_TITLE = "Upload access has been restricted.";
const DEFAULT_BLOCKED_UPLOAD_MESSAGE =
  "Your access to upload to the media library has been restricted by staff. Please contact staff if you have questions or think this is a mistake.";

function normalizePlainTextForSubmit(value, { maxLength = 200, allowNewlines = false } = {}) {
  let text = String(value || "");
  text = text.replace(/<[^>]*>/g, "");
  text = text.replace(/\r\n/g, "\n").replace(/\r/g, "\n");

  if (allowNewlines) {
    text = text.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "");
    text = text.replace(/[\t ]+/g, " ");
    text = text.replace(/\n{3,}/g, "\n\n");
  } else {
    text = text.replace(/[\u0000-\u001F\u007F]/g, " ");
    text = text.replace(/\s+/g, " ");
  }

  text = text.trim();
  if (maxLength > 0 && text.length > maxLength) {
    text = text.slice(0, maxLength);
  }
  return text;
}

function normalizePlainTextForTyping(value, { maxLength = 200, allowNewlines = false } = {}) {
  let text = String(value || "");
  text = text.replace(/<[^>]*>/g, "");
  text = text.replace(/\r\n/g, "\n").replace(/\r/g, "\n");

  if (allowNewlines) {
    text = text.replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]/g, "");
    text = text.replace(/\t/g, " ");
    text = text.replace(/\n{3,}/g, "\n\n");
  } else {
    text = text.replace(/[\u0000-\u001F\u007F]/g, " ");
    text = text.replace(/[\n\r\t]+/g, " ");
  }

  if (maxLength > 0 && text.length > maxLength) {
    text = text.slice(0, maxLength);
  }
  return text;
}

function normalizeTagValue(value) {
  let text = normalizePlainTextForSubmit(value, {
    maxLength: MAX_TAG_LENGTH,
    allowNewlines: false,
  });
  text = text.replace(/,/g, " ").replace(/\s+/g, " ").trim().toLowerCase();
  return text;
}

function normalizeUsernameFilter(value) {
  let text = normalizePlainTextForTyping(value, {
    maxLength: MAX_USERNAME_FILTER_LENGTH,
    allowNewlines: false,
  });
  text = text.replace(/^@+/, "").trim();
  return text.slice(0, MAX_USERNAME_FILTER_LENGTH);
}

function searchTerms(value) {
  const text = normalizePlainTextForSubmit(value, {
    maxLength: MAX_SEARCH_LENGTH,
    allowNewlines: false,
  }).toLowerCase();

  return text.split(/\s+/g).filter(Boolean);
}

function normalizedSearchQuery(value) {
  return normalizePlainTextForSubmit(value, {
    maxLength: MAX_SEARCH_LENGTH,
    allowNewlines: false,
  });
}

function pickAllowedValue(value, allowedValues, defaultValue = "") {
  const v = String(value || "").trim();
  return allowedValues.includes(v) ? v : defaultValue;
}

function normalizeSortValue(value) {
  return pickAllowedValue(value, SORT_VALUES, DEFAULT_SORT_BY);
}

function parseBoundedInteger(value, { defaultValue, min, max, allowedValues = null } = {}) {
  const n = parseInt(value, 10);
  if (!Number.isFinite(n)) return defaultValue;

  const bounded = Math.min(Math.max(n, min), max);
  if (allowedValues && !allowedValues.includes(bounded)) return defaultValue;

  return bounded;
}

function uniqStrings(arr) {

  const seen = new Set();
  const out = [];
  for (const v of arr || []) {
    const s = String(v || "").trim();
    if (!s) continue;
    const key = s.toLowerCase();
    if (seen.has(key)) continue;
    seen.add(key);
    out.push(s);
  }
  return out;
}

function normalizePermissionGroups(groups) {
  return uniqStrings((groups || []).map((g) => String(g || "").trim()).filter(Boolean));
}

function normalizePermissionsPayload(raw) {
  if (!raw || typeof raw !== "object") return null;

  return {
    can_view: raw.can_view !== false,
    can_upload: raw.can_upload !== false,
    access_blocked: raw.access_blocked === true,
    view_blocked: raw.view_blocked === true || raw.access_blocked === true,
    upload_blocked: raw.upload_blocked === true,
    upload_only_blocked: raw.upload_only_blocked === true,
    viewer_groups: normalizePermissionGroups(raw.viewer_groups),
    uploader_groups: normalizePermissionGroups(raw.uploader_groups),
  };
}

function normalizeReportsPayload(raw) {
  if (!raw || typeof raw !== "object") {
    return { enabled: false, reasons: REPORT_REASON_FALLBACKS };
  }

  const reasons = Array.isArray(raw.reasons)
    ? raw.reasons
        .map((entry) => ({
          id: normalizePlainTextForSubmit(entry?.id, { maxLength: 40, allowNewlines: false }),
          label: normalizeNoticeText(entry?.label, { maxLength: 120 }),
        }))
        .filter((entry) => entry.id && entry.label)
    : [];

  return {
    enabled: raw.enabled === true,
    reasons: reasons.length ? reasons : REPORT_REASON_FALLBACKS,
  };
}

function normalizeCommentsPayload(raw) {
  if (!raw || typeof raw !== "object") {
    return {
      enabled: false,
      can_comment: false,
      page_size: DEFAULT_COMMENTS_PAGE_SIZE,
      max_length: DEFAULT_COMMENT_MAX_LENGTH,
      deep_link_path: "/media-library",
      edit_enabled: false,
      edit_window_minutes: DEFAULT_COMMENT_EDIT_WINDOW_MINUTES,
      can_edit: false,
      likes_enabled: false,
      can_like: false,
      reports_enabled: false,
      can_report: false,
      report_reasons: COMMENT_REPORT_REASON_FALLBACKS,
    };
  }

  const reportReasons = Array.isArray(raw.report_reasons)
    ? raw.report_reasons
        .map((entry) => ({
          id: normalizePlainTextForSubmit(entry?.id, { maxLength: 40, allowNewlines: false }),
          label: normalizeNoticeText(entry?.label, { maxLength: 120 }),
        }))
        .filter((entry) => entry.id && entry.label)
    : [];

  return {
    enabled: raw.enabled === true,
    can_comment: raw.can_comment !== false,
    page_size: parseBoundedInteger(raw.page_size, {
      defaultValue: DEFAULT_COMMENTS_PAGE_SIZE,
      min: 5,
      max: 100,
    }),
    max_length: parseBoundedInteger(raw.max_length, {
      defaultValue: DEFAULT_COMMENT_MAX_LENGTH,
      min: 50,
      max: 5000,
    }),
    deep_link_path: normalizeSameSitePath(raw.deep_link_path, "/media-library"),
    edit_enabled: raw.edit_enabled === true,
    edit_window_minutes: parseBoundedInteger(raw.edit_window_minutes, {
      defaultValue: DEFAULT_COMMENT_EDIT_WINDOW_MINUTES,
      min: 0,
      max: 1440,
    }),
    can_edit: raw.can_edit === true,
    likes_enabled: raw.likes_enabled === true,
    can_like: raw.can_like === true,
    reports_enabled: raw.reports_enabled === true,
    can_report: raw.can_report === true,
    report_reasons: reportReasons.length ? reportReasons : COMMENT_REPORT_REASON_FALLBACKS,
  };
}

function normalizeLikesPayload(raw) {
  const visibility = String(raw?.visibility || "owner").trim().toLowerCase();

  return {
    enabled: raw?.enabled !== false,
    visibility: ["owner", "everyone"].includes(visibility) ? visibility : "owner",
  };
}

function mediaCommentAuthor(comment) {
  const author = comment?.user || comment?.comment_author || comment?.author;
  return author && typeof author === "object" ? author : {};
}

function cleanCommentUsername(username) {
  const u = String(username || "").trim();
  return u.startsWith("@") ? u.slice(1) : u;
}

function mediaCommentAuthorUsername(comment) {
  return cleanCommentUsername(mediaCommentAuthor(comment)?.username || "unknown");
}

function mediaCommentProfileUrl(comment) {
  const raw = mediaCommentAuthor(comment)?.profile_url;
  if (raw) return raw;
  return `/u/${mediaCommentAuthorUsername(comment)}`;
}

function mediaCommentAvatarUrl(comment) {
  const template = mediaCommentAuthor(comment)?.avatar_template;
  if (!template) return null;

  const url = String(template).replace("{size}", "45");
  if (url.startsWith("//")) {
    const protocol = typeof window !== "undefined" ? window.location.protocol : "https:";
    return `${protocol}${url}`;
  }
  return url;
}

function mediaCommentPermalinkUrl(comment, item = null, commentsConfig = null) {
  const direct = normalizeSafeLinkUrl(comment?.comment_url || comment?._comment_url);
  if (direct) return direct;

  const publicId = String(
    comment?.media_public_id ||
      comment?._media_public_id ||
      item?.public_id ||
      ""
  ).trim();
  const commentId = parseInt(comment?.id, 10);
  if (!publicId || !Number.isFinite(commentId) || commentId <= 0) return "#";

  const path = normalizeSameSitePath(
    comment?.deep_link_path || comment?._deep_link_path || commentsConfig?.deep_link_path,
    "/media-library"
  );
  const params = new URLSearchParams();
  params.set("media", publicId);
  params.set("comment", String(commentId));

  try {
    if (typeof window !== "undefined") {
      return `${window.location.origin}${path}?${params.toString()}`;
    }
  } catch {
    // ignore and use same-site relative URL below
  }

  return `${path}?${params.toString()}`;
}

function displayAccessGroupName(group) {
  const s = String(group || "").trim();
  const trustLevel = s.match(/^trust_level_(\d+)$/i);
  if (trustLevel) return `trust level ${trustLevel[1]}`;
  return s;
}

function accessGroupsLabel(groups) {
  const list = normalizePermissionGroups(groups).map(displayAccessGroupName);
  if (!list.length) return "all logged-in users";
  return list.join(", ");
}

function siteSettingText(settings, key, fallback, { maxLength = MAX_ACCESS_MESSAGE_BODY_LENGTH } = {}) {
  const raw = settings?.[key];
  const text = normalizeNoticeText(raw == null ? fallback : raw, { maxLength });
  return text || fallback;
}

function accessMessage(settings, key, fallback, groupsLabel) {
  const template = siteSettingText(settings, key, fallback, {
    maxLength: MAX_ACCESS_MESSAGE_BODY_LENGTH,
  });
  return template.replace(/\{groups\}/g, groupsLabel);
}

function isProcessingStatus(status) {
  return status === "queued" || status === "processing";
}

// ---- HLS helpers (milestone 1) ---------------------------------------------

const HLS_MIME = "application/vnd.apple.mpegurl";
const DEFAULT_HLS_JS_URL = "https://cdn.jsdelivr.net/npm/hls.js@1.5.14/dist/hls.min.js";
const DEFAULT_HLS_JS_ALLOWED_URL_PREFIXES = "https://cdn.jsdelivr.net/npm/hls.js@|https://unpkg.com/hls.js@";

const _loadedScripts = new Map();
function loadScriptOnce(url, integrity = "") {
  const u = String(url || "").trim();
  const sri = String(integrity || "").trim();
  if (!u) return Promise.resolve(false);

  const cacheKey = `${u}\n${sri}`;
  if (_loadedScripts.has(cacheKey)) return _loadedScripts.get(cacheKey);

  const p = new Promise((resolve, reject) => {
    try {
      const existing = Array.from(document.querySelectorAll("script[src]")).find(
        (script) => script.src === u
      );

      if (existing) {
        const existingIntegrity = normalizeHlsScriptIntegrity(existing.integrity);
        if (sri && existingIntegrity !== sri) {
          reject(
            new Error(
              "An hls.js script from this URL is already present without the configured integrity value. Reload the page after updating the component settings."
            )
          );
          return;
        }

        resolve(true);
        return;
      }
    } catch {
      // Ignore lookup failures and continue with a new script element.
    }

    const script = document.createElement("script");
    script.src = u;
    script.async = true;

    if (sri) {
      script.integrity = sri;
      script.crossOrigin = "anonymous";
    }

    script.onload = () => resolve(true);
    script.onerror = () => {
      try {
        script.remove();
      } catch {
        // ignore cleanup failures
      }
      reject(
        new Error(
          sri
            ? "The hls.js script could not be loaded or did not match the configured integrity value."
            : "The hls.js script could not be loaded."
        )
      );
    };

    document.head.appendChild(script);
  });

  _loadedScripts.set(cacheKey, p);
  p.catch(() => {
    if (_loadedScripts.get(cacheKey) === p) {
      _loadedScripts.delete(cacheKey);
    }
  });
  return p;
}

// Firefox Android can expose native HLS as well as MSE. Do not apply this
// compatibility path to desktop Firefox, Firefox on iOS, or Chromium.
function isFirefoxOnAndroid() {
  const ua = typeof navigator === "undefined" ? "" : navigator.userAgent || "";
  return /\bAndroid\b/i.test(ua) && /\bFirefox\/\d/i.test(ua);
}

function canPlayNativeHls(videoEl) {
  try {
    return !!videoEl?.canPlayType && videoEl.canPlayType(HLS_MIME) !== "";
  } catch {
    return false;
  }
}


function formatDurationSeconds(totalSeconds) {
  const n = Number(totalSeconds);
  if (!Number.isFinite(n) || n <= 0) return null;

  const s = Math.max(0, Math.floor(n));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;

  if (h > 0) {
    return `${h}:${String(m).padStart(2, "0")}:${String(sec).padStart(2, "0")}`;
  }

  return `${m}:${String(sec).padStart(2, "0")}`;
}

function formatDateShort(iso) {
  if (!iso) return null;
  try {
    const d = new Date(iso);
    if (Number.isNaN(d.getTime())) return null;

    const locale = I18n?.locale || document?.documentElement?.lang || undefined;
    return new Intl.DateTimeFormat(locale, {
      year: "numeric",
      month: "short",
      day: "2-digit",
    }).format(d);
  } catch (e) {
    return null;
  }
}

// Thumbnail loader limits (to avoid Nginx 429)
const THUMB_RETRY_LIMIT = 3;
const THUMB_RETRY_BASE_DELAY_MS = 500;
const TRANSPARENT_GIF =
  "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==";


// Player icon fallbacks (FontAwesome 5/6 naming differences across Discourse versions)
const FULLSCREEN_ENTER_ICON_CANDIDATES = ["maximize", "expand"];
const FULLSCREEN_EXIT_ICON_CANDIDATES = ["minimize", "compress"];
const VOLUME_ON_ICON_CANDIDATES = ["volume-high", "volume-up"];
const VOLUME_OFF_ICON_CANDIDATES = ["volume-xmark", "volume-mute"];

const GENDER_LABEL_FALLBACKS = {
  male: "Male hearts",
  female: "Female hearts",
  both: "Both male and female hearts",
  non_binary: "Non-binary hearts",
  objects: "Heart-related objects",
  other: "Other",
};

function stripLeadingDecorations(value) {
  return String(value || "").replace(/^[^A-Za-z0-9]+/, "").trim();
}

function normalizeGenderValue(raw) {
  const input = String(raw || "").trim();
  if (!input) return "";

  const normalized = input.toLowerCase().replace(/[\s-]+/g, "_");
  if (Object.prototype.hasOwnProperty.call(GENDER_LABEL_FALLBACKS, normalized)) {
    return normalized;
  }

  const stripped = stripLeadingDecorations(input).toLowerCase();
  const compact = stripped.replace(/[\s_-]+/g, "");

  for (const [key, fallback] of Object.entries(GENDER_LABEL_FALLBACKS)) {
    const keyVariants = [
      key,
      key.replace(/_/g, " "),
      String(fallback || "").trim().toLowerCase(),
    ];

    try {
      const i18nKey = `media_gallery.genders.${key}`;
      if (I18n?.exists?.(i18nKey)) {
        keyVariants.push(stripLeadingDecorations(I18n.t(i18nKey)).toLowerCase());
      }
    } catch {
      // ignore and keep the static variants
    }

    if (
      keyVariants.some((variant) => {
        const v = String(variant || "").trim().toLowerCase();
        return v === stripped || v.replace(/[\s_-]+/g, "") === compact;
      })
    ) {
      return key;
    }
  }

  if (stripped.includes("female")) return "female";
  if (stripped.includes("male") && !stripped.includes("female")) return "male";
  if (stripped.includes("non") && stripped.includes("binary")) return "non_binary";
  if (stripped.includes("both")) return "both";
  if (stripped.includes("object")) return "objects";
  if (stripped.includes("other")) return "other";

  return "";
}

function iconAvailable(name) {
  if (!name) return false;
  try {
    const n = iconNode(name);
    if (!n) return false;
    const html = typeof n === "string" ? n : (n?.toString?.() || n?.outerHTML || "");
    // When the icon is missing, Discourse typically returns a fallback icon.
    // In that case the requested icon name will not match the class or sprite reference.
    return html.includes(`d-icon-${name}`) || html.includes(`#${name}`);
  } catch {
    return false;
  }
}

function normalizeThemeUploadUrl(value) {
  if (!value) return "";
  if (typeof value === "string") return value;
  if (typeof value === "object") {
    return (
      value.url ||
      value.upload_url ||
      value.original_url ||
      value.short_url ||
      ""
    );
  }
  return String(value || "");
}

const BYTES_PER_MB = 1024 * 1024;

function normalizeExtension(value) {
  return String(value || "").trim().toLowerCase().replace(/^\./, "");
}

function fileExtension(file) {
  const name = String(file?.name || "");
  const dot = name.lastIndexOf(".");
  return dot >= 0 ? normalizeExtension(name.slice(dot + 1)) : "";
}

function inferUploadMediaTypeFromFile(file, policy = null) {
  const mime = String(file?.type || "").toLowerCase();
  const ext = fileExtension(file);
  const allowed = policy?.allowed_extensions || {};

  if (mime.startsWith("image/")) return "image";
  if (mime.startsWith("audio/")) return "audio";
  if (mime.startsWith("video/")) return "video";

  if ((allowed.image || []).includes(ext) || /^(jpg|jpeg|png|webp|gif|bmp|tif|tiff|avif)$/i.test(ext)) return "image";
  if ((allowed.audio || []).includes(ext) || /^(mp3|m4a|aac|wav|ogg|flac|opus)$/i.test(ext)) return "audio";
  if ((allowed.video || []).includes(ext) || /^(mp4|m4v|webm|mkv)$/i.test(ext)) return "video";

  return null;
}

function formatMb(value) {
  const n = Number(value || 0);
  if (!Number.isFinite(n) || n <= 0) return "0";
  return Number.isInteger(n) ? String(n) : n.toFixed(1).replace(/\.0$/, "");
}

function formatBytesAsMb(bytes) {
  const n = Number(bytes || 0);
  if (!Number.isFinite(n) || n <= 0) return "0";
  return formatMb(n / BYTES_PER_MB);
}

function pluralizeLabel(value, one, many) {
  const n = Number(value || 0);
  return `${n} ${n === 1 ? one : many}`;
}

function formatDurationLabel(seconds) {
  const total = Math.max(0, Math.round(Number(seconds || 0)));
  if (total < 60) return pluralizeLabel(total, "second", "seconds");

  const minutes = Math.floor(total / 60);
  const remainder = total % 60;
  if (remainder === 0) {
    return pluralizeLabel(minutes, "minute", "minutes");
  }

  return `${pluralizeLabel(minutes, "minute", "minutes")} ${pluralizeLabel(remainder, "second", "seconds")}`;
}

function mediaTypeLabel(mediaType) {
  switch (String(mediaType || "")) {
    case "video":
      return "video";
    case "audio":
      return "audio file";
    case "image":
      return "image";
    default:
      return "file";
  }
}

function buildUnsupportedFileTypeMessage(file, policy = null) {
  const ext = fileExtension(file);
  const allowed = policy?.allowed_extensions || {};
  const image = (allowed.image || []).join(", ") || "jpg, jpeg, png, webp";
  const audio = (allowed.audio || []).join(", ") || "mp3, m4a, ogg, wav";
  const video = (allowed.video || []).join(", ") || "mp4, webm, mkv";
  const suffix = ext ? ` (.${ext})` : "";
  return `This file type${suffix} is not supported. Allowed extensions: images (${image}), audio (${audio}), video (${video}).`;
}

function buildUnsupportedExtensionMessage(file, mediaType, allowedExtensions) {
  const ext = fileExtension(file) || "unknown";
  const allowed = (allowedExtensions || []).join(", ") || "none configured";
  return `Files with the .${ext} extension are not allowed for ${mediaType} uploads. Allowed extensions: ${allowed}.`;
}

function buildSiteUploadTooLargeMessage(file, maxMb) {
  return `This file is too large to upload (${formatBytesAsMb(file?.size)} MB). The site upload limit is ${formatMb(maxMb)} MB.`;
}

function buildPluginUploadTooLargeMessage(file, maxMb) {
  return `This file is too large (${formatBytesAsMb(file?.size)} MB). The maximum allowed size is ${formatMb(maxMb)} MB.`;
}

function buildTypeUploadTooLargeMessage(file, mediaType, maxMb) {
  return `This ${mediaTypeLabel(mediaType)} is too large (${formatBytesAsMb(file?.size)} MB). The maximum allowed ${mediaType} size is ${formatMb(maxMb)} MB.`;
}

function buildDurationTooLongMessage(mediaType, actualSeconds, maxSeconds) {
  return `This ${mediaTypeLabel(mediaType)} is too long (${formatDurationLabel(actualSeconds)}). The maximum allowed ${mediaType} duration is ${formatDurationLabel(maxSeconds)}.`;
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function createUploadCancelledError() {
  const error = new Error("Upload cancelled.");
  error.hbUploadCancelled = true;
  return error;
}

function shouldRetryChunkUpload(error) {
  const status = Number(error?.jqXHR?.status || 0);
  if (status === 507) return false;
  return status === 0 || status === 408 || status === 429 || status >= 500;
}

function normalizePositiveInteger(value, fallback = 0) {
  const n = Number(value || 0);
  if (!Number.isFinite(n) || n <= 0) return fallback;
  return Math.floor(n);
}

function probeLocalMediaDuration(file, mediaType) {
  return new Promise((resolve) => {
    try {
      if (!file || !["video", "audio"].includes(String(mediaType || ""))) {
        resolve(null);
        return;
      }

      const url = URL.createObjectURL(file);
      const el = document.createElement(mediaType === "audio" ? "audio" : "video");
      let settled = false;

      const cleanup = () => {
        try {
          el.removeAttribute("src");
          el.load?.();
        } catch {
          // ignore
        }

        try {
          URL.revokeObjectURL(url);
        } catch {
          // ignore
        }
      };

      const finish = (value) => {
        if (settled) return;
        settled = true;
        cleanup();
        resolve(Number.isFinite(value) && value > 0 ? value : null);
      };

      el.preload = "metadata";
      el.onloadedmetadata = () => finish(Number(el.duration));
      el.onerror = () => finish(null);
      el.src = url;
    } catch {
      resolve(null);
    }
  });
}

export default class MediaGalleryPage extends Component {
  @service appEvents;
  @service router;
  @service currentUser;
  @service siteSettings;
  @service("theme-settings") themeSettings;

  // Tabs
  @tracked activeTab = "all"; // all | mine

  // Loading / messaging
  @tracked loading = false;
  @tracked errorMessage = null;
  @tracked noticeMessage = null;

  // Data
  @tracked items = [];
  @tracked page = 1;
  @tracked perPage = 20;
  @tracked total = 0;

  // Filters
  @tracked q = "";
  @tracked uploader = "";
  @tracked uploaderSuggestions = [];
  @tracked uploaderSuggestionsOpen = false;
  @tracked uploaderSuggestionsLoading = false;
  @tracked mediaType = "";
  @tracked gender = "";
  @tracked status = ""; // only for "mine"
  @tracked sortBy = DEFAULT_SORT_BY;

  // Tags (filters) - multi-select UI state
  @tracked tagsSelected = [];
  @tracked filterTagsQuery = "";
  @tracked filterTagsOpen = false;

  // Upload UI
  @tracked showUpload = false;
  @tracked uploadBusy = false;
  @tracked uploadProgressPercent = 0;
  @tracked uploadProgressText = "";
  @tracked chunkedUploadSessionId = null;
  @tracked chunkedUploadCancelling = false;
  @tracked uploadFile = null;
  @tracked uploadTitle = "";
  @tracked uploadDescription = "";
  // NOTE: kept as `gender` for backwards compatibility with the plugin API,
  // but used as a "file contains" / subject selector in the UI.
  @tracked uploadGender = "";
  @tracked uploadAuthorized = false;
  @tracked watermarkConfig = null;
  @tracked uploadPolicy = null;
  @tracked permissions = null;
  @tracked reportsConfig = { enabled: false, reasons: REPORT_REASON_FALLBACKS };
  @tracked commentsConfig = { enabled: false, can_comment: false, page_size: DEFAULT_COMMENTS_PAGE_SIZE, max_length: DEFAULT_COMMENT_MAX_LENGTH, deep_link_path: "/media-library", edit_enabled: false, edit_window_minutes: DEFAULT_COMMENT_EDIT_WINDOW_MINUTES, can_edit: false, likes_enabled: false, can_like: false, reports_enabled: false, can_report: false, report_reasons: COMMENT_REPORT_REASON_FALLBACKS };
  @tracked likesConfig = { enabled: false, visibility: "owner" };
  @tracked mediaConfigLoaded = false;
  @tracked uploadWatermarkEnabled = true;
  @tracked uploadWatermarkPresetId = "";

  // Tags (upload) - multi-select UI state
  @tracked uploadTagsSelected = [];
  @tracked uploadTagsQuery = "";
  @tracked uploadTagsOpen = false;

  // Duplicate upload confirmation
  @tracked duplicateUploadMessage = null;
  @tracked duplicateUploadDetails = null;
  @tracked pendingDuplicateUploadPayload = null;

  // Upload feedback modal (file/upload-related errors and warnings)
  @tracked uploadFeedbackOpen = false;
  @tracked uploadFeedbackType = "error";
  @tracked uploadFeedbackTitle = "";
  @tracked uploadFeedbackMessage = "";

  // Preview modal
  @tracked previewOpen = false;
  @tracked previewItem = null;
  @tracked previewStreamUrl = null;
  @tracked previewLoading = false;
  @tracked previewStreamLoading = false;
  @tracked previewRetryCount = 0;
  @tracked previewAspect = null;
  @tracked previewAr = 1;
  @tracked previewPlayerMaxW = null;
  @tracked previewPanelMaxH = null;
  // True after the first frame has loaded for video/audio. Used to keep the poster visible
  // until playback data is available, preventing a white flash / layout jump.
  @tracked previewHasLoadedData = false;

  // Preview player state (custom controls)
  @tracked previewIsPlaying = false;
  @tracked previewCurrentTime = 0;
  @tracked previewDuration = 0;
  @tracked previewMuted = false;
  @tracked previewVolume = 1;
  @tracked previewIsFullscreen = false;
  @tracked previewPseudoFullscreen = false;
  @tracked previewOverlay = null;
  @tracked previewOverlayPositionIndex = 0;
  @tracked previewTab = "details";

  // Comments panel
  @tracked comments = [];
  @tracked commentsLoaded = false;
  @tracked commentsLoading = false;
  @tracked commentsHasMoreBefore = false;
  @tracked commentsBeforeId = null;
  @tracked commentsError = "";
  @tracked commentBody = "";
  @tracked commentSubmitting = false;
  @tracked editingCommentId = null;
  @tracked editingCommentBody = "";
  @tracked editingCommentSubmitting = false;
  @tracked highlightedCommentId = null;

  // Report modal
  @tracked reportOpen = false;
  @tracked reportItem = null;
  @tracked reportTargetType = "media";
  @tracked reportComment = null;
  @tracked reportReason = "";
  @tracked reportMessage = "";
  @tracked reportBusy = false;
  @tracked reportError = "";

  // Like details modal
  @tracked likesModalOpen = false;
  @tracked likesModalItem = null;
  @tracked likesModalUsers = [];
  @tracked likesModalTotal = 0;
  @tracked likesModalLoading = false;
  @tracked likesModalError = "";
  @tracked likesModalLoaded = false;

  // Delete confirmation modal
  @tracked deleteOpen = false;
  @tracked deleteItem = null;
  @tracked deleteBusy = false;

  // Edit modal
  @tracked editOpen = false;
  @tracked editItem = null;
  @tracked editBusy = false;
  @tracked editTitle = "";
  @tracked editDescription = "";
  @tracked editGender = "";
  @tracked editTagsSelected = [];
  @tracked editTagsQuery = "";
  @tracked editTagsOpen = false;

  _pollTimer = null;
  _boundDocClick = null;
  _boundKeydown = null;
  _boundResize = null;
  _boundFullscreenChange = null;
  _previewMeasureRaf = null;

  _previewMediaEl = null;
  _previewPlayerEl = null;
  _previewLastVolume = 1;

  _previewStreamToken = null;
  _previewSecurity = null;
  _previewHeartbeatTimer = null;
  _previewIdleRevokeTimer = null;
  _previewIdleRevokeToken = null;
  _previewIdleResumeTime = null;
  _previewRevokePromise = null;
  _previewOverlayTimer = null;

  _previewHls = null;
  _previewHlsStoppedByPause = false;
  _previewHlsStoppedByBufferGuard = false;
  _previewHlsBufferGuardTimer = null;
  _previewSourceAttached = false;
  _previewIsHls = false;
  _previewTriedStreamFallback = false;


  // Cache the first available icon name for this Discourse instance
  _playerIconCache = new Map();

  _destroyed = false;

  // Thumbnail retry/failure state (keyed by public_id)
  _thumbRetryById = new Map();
  _thumbFailures = new Set();

  _mediaTypeSelectEl = null;
  _genderSelectEl = null;
  _uploaderSuggestTimer = null;
  _uploaderSuggestSeq = 0;

  // Some endpoints may 500 when receiving a tags parameter. Track per endpoint
  // to avoid repeated failing requests (and noisy console/network errors).
  _tagsBrokenByEndpoint = new Map();
  _pendingOpenPublicId = null;
  _pendingOpenCommentId = null;
  _lastHandledDeepLinkKey = null;
  _deepLinkOpenPromise = null;
  _boundRouteDidChange = null;
  _chunkedUploadCancelled = false;
  _chunkedUploadCompleted = false;

  // Media items from the backend have historically used different keys/values
  // for type (media_type/type/etc). Normalize once to keep templates robust.
  _normalizeMediaType(raw) {
    const s = String(raw || "")
      .trim()
      .toLowerCase();

    if (!s) return "";
    if (s === "img") return "image";

    // Be permissive for future backend variations.
    if (s.includes("audio")) return "audio";
    if (s.includes("video")) return "video";
    if (s.includes("image") || s.includes("photo") || s.includes("picture")) return "image";
    return s;
  }

  _decorateItem(item) {
    if (!item || typeof item !== "object") return item;
    const mt = this._normalizeMediaType(item.media_type || item.type || item.mediaType);
    const status = String(item.status || "").trim().toLowerCase();
    const hasThumbnail = !!item.thumbnail_url;

    // Public ready media can intentionally omit `status` from the API payload.
    // The public index already filters to ready media, so use `playable` +
    // thumbnail presence as a safe display hint. Without this fallback Firefox/
    // alternate sessions can keep showing the generic "Loading" placeholder even
    // though the same thumbnail URL is valid and works in the preview overlay.
    const displayReady =
      status === "ready" ||
      (!status && item.playable !== false && (hasThumbnail || mt === "audio"));

    // Reset playback hardening state
    this._stopPreviewHeartbeat();
    this._stopPreviewIdleRevokeTimer();
    this._previewSecurity = null;
    this._previewStreamToken = null;
    return {
      ...item,
      _hb_media_type: mt,
      _hb_display_ready: displayReady,
      _hb_blur_thumb: this._shouldBlurThumbnail(item, mt),
    };
  }

  get previewMediaType() {
    return this.previewItem?._hb_media_type || this._normalizeMediaType(this.previewItem?.media_type || this.previewItem?.type);
  }

  get audioPlaceholderUrl() {
    let raw;

    try {
      if (typeof settings !== "undefined") {
        raw = settings.audio_placeholder;
      }
    } catch {
      // ignore; fall back to the theme-settings service below
    }

    return (
      normalizeThemeUploadUrl(raw) ||
      normalizeThemeUploadUrl(this.themeSettings?.getSetting?.("audio_placeholder")) ||
      normalizeThemeUploadUrl(this.themeSettings?.audio_placeholder)
    );
  }

  constructor() {
    super(...arguments);

    this._boundDocClick = (e) => this.onDocumentClick(e);
    document.addEventListener("click", this._boundDocClick);

    // Best-effort devtools shortcut blocking while the preview modal is open.
    // NOTE: This can always be bypassed by determined users.
    this._boundKeydown = (e) => this.onDocumentKeydown(e);
    document.addEventListener("keydown", this._boundKeydown, true);

    this._boundResize = () => this.onWindowResize();
    window.addEventListener("resize", this._boundResize);

    this._boundFullscreenChange = () => this.onFullscreenChange();
    document.addEventListener("fullscreenchange", this._boundFullscreenChange);
    document.addEventListener("webkitfullscreenchange", this._boundFullscreenChange);

    this._boundRouteDidChange = () => this._handleUrlMediaDeepLink({ fromRouteChange: true });
    try {
      this.router?.on?.("routeDidChange", this._boundRouteDidChange);
    } catch {
      // ignore; direct URL parsing still runs during initial load
    }

    this.restoreStateFromUrl();
    this.initializeMediaGallery();
  }

  async initializeMediaGallery() {
    this.loading = true;

    await this.loadMediaConfig();

    if (this.viewAccessDenied) {
      this.errorMessage = null;
      this.items = [];
      this.total = 0;
      this.loading = false;
      return;
    }

    await this.refresh();
  }

  async loadMediaConfig() {
    try {
      const res = await ajax("/media/config");
      this.watermarkConfig = res?.watermark || null;
      this.uploadPolicy = res?.upload_policy || null;
      this.permissions = normalizePermissionsPayload(res?.permissions);
      this.reportsConfig = normalizeReportsPayload(res?.reports);
      this.commentsConfig = normalizeCommentsPayload(res?.comments);
      this.likesConfig = normalizeLikesPayload(res?.likes);

      // Defaults for the upload UI
      if (this.watermarkConfig?.enabled) {
        this.uploadWatermarkEnabled = true;

        // Newer plugin versions may return default_choice (string or {value,label}); older versions return default_preset_id.
        const dc = this.watermarkConfig?.default_choice;
        this.uploadWatermarkPresetId =
          (typeof dc === "string" ? dc : dc?.value) || this.watermarkConfig?.default_preset_id || "";
      }
    } catch (e) {
      const status = Number(e?.jqXHR?.status || 0);
      this.watermarkConfig = null;
      this.uploadPolicy = null;
      this.reportsConfig = { enabled: false, reasons: REPORT_REASON_FALLBACKS };
      this.commentsConfig = { enabled: false, can_comment: false, page_size: DEFAULT_COMMENTS_PAGE_SIZE, max_length: DEFAULT_COMMENT_MAX_LENGTH, deep_link_path: "/media-library", edit_enabled: false, edit_window_minutes: DEFAULT_COMMENT_EDIT_WINDOW_MINUTES, can_edit: false, likes_enabled: false, can_like: false, reports_enabled: false, can_report: false, report_reasons: COMMENT_REPORT_REASON_FALLBACKS };
      this.likesConfig = { enabled: false, visibility: "owner" };

      if (status === 403 || status === 404) {
        this.permissions = {
          can_view: false,
          can_upload: false,
          access_blocked: false,
          viewer_groups: [],
          uploader_groups: [],
        };
      } else {
        this.permissions = null;
      }
    } finally {
      this.mediaConfigLoaded = true;
    }
  }

  willDestroy() {
    super.willDestroy(...arguments);
    this.stopPolling();

    this._destroyed = true;

    if (this._boundDocClick) {
      document.removeEventListener("click", this._boundDocClick);
      this._boundDocClick = null;
    }

    if (this._boundKeydown) {
      document.removeEventListener("keydown", this._boundKeydown, true);
      this._boundKeydown = null;
    }

    if (this._boundResize) {
      window.removeEventListener("resize", this._boundResize);
      this._boundResize = null;
    }

    if (this._boundFullscreenChange) {
      document.removeEventListener("fullscreenchange", this._boundFullscreenChange);
      document.removeEventListener("webkitfullscreenchange", this._boundFullscreenChange);
      this._boundFullscreenChange = null;
    }

    if (this._boundRouteDidChange) {
      try {
        this.router?.off?.("routeDidChange", this._boundRouteDidChange);
      } catch {
        // ignore
      }
      this._boundRouteDidChange = null;
    }

    this._stopPreviewOverlayRotation();
    this._stopPreviewIdleRevokeTimer();
    this._setPreviewBodyClass(false);
    this._clearUploaderSuggestTimer();
    this._setLikeDetailsBodyClass(false);
  }

  _setPreviewBodyClass(enabled) {
    try {
      const active = Boolean(enabled);
      document.documentElement?.classList?.toggle("hb-media-preview-open", active);
      document.body?.classList?.toggle("hb-media-preview-open", active);

      if (!active) {
        this._clearNativeCardLayer();
      }
    } catch {
      // ignore
    }
  }

  _setLikeDetailsBodyClass(enabled) {
    try {
      const active = Boolean(enabled);
      document.documentElement?.classList?.toggle("hb-media-like-details-open", active);
      document.body?.classList?.toggle("hb-media-like-details-open", active);

      if (!active && !this.previewOpen) {
        this._clearNativeCardLayer();
      }
    } catch {
      // ignore
    }
  }

  _clearNativeCardLayer() {
    try {
      if (this._nativeCardLayerObserver) {
        this._nativeCardLayerObserver.disconnect?.();
        this._nativeCardLayerObserver = null;
      }

      if (this._nativeCardLayerTimer) {
        clearTimeout(this._nativeCardLayerTimer);
        this._nativeCardLayerTimer = null;
      }

      document
        .querySelectorAll(".hb-media-native-card-layer, .hb-media-native-card-popup")
        .forEach((el) => {
          el.classList?.remove("hb-media-native-card-layer");
          el.classList?.remove("hb-media-native-card-popup");
        });
    } catch {
      // ignore
    }
  }

  _raiseNativeCardLayer() {
    const apply = () => {
      try {
        const selectors = [
          "#d-menu-portals",
          ".d-menu-portals",
          ".fk-d-menu-modal",
          ".fk-d-menu-content",
          ".floating-ui-portal",
          ".ember-basic-dropdown-content",
          "#user-card",
          "#group-card",
          ".user-card",
          ".group-card",
          ".card-contents",
          ".card-content",
        ];

        document.querySelectorAll(selectors.join(",")).forEach((el) => {
          if (!el?.classList) return;

          const isKnownCard =
            el.id === "user-card" ||
            el.id === "group-card" ||
            el.classList.contains("user-card") ||
            el.classList.contains("group-card") ||
            Boolean(el.closest?.("#user-card,#group-card,.user-card,.group-card"));

          const looksLikeCardContent =
            el.classList.contains("card-contents") ||
            (el.classList.contains("card-content") &&
              Boolean(
                el.querySelector?.(
                  ".user-card-avatar,.user-card-controls,.names,.metadata,.card-row,[data-user-card]"
                )
              ));

          const isKnownPortal =
            el.id === "d-menu-portals" ||
            el.classList.contains("d-menu-portals") ||
            el.classList.contains("fk-d-menu-modal") ||
            el.classList.contains("fk-d-menu-content") ||
            el.classList.contains("floating-ui-portal") ||
            el.classList.contains("ember-basic-dropdown-content");

          if (!(isKnownCard || looksLikeCardContent || isKnownPortal)) return;

          el.classList.add("hb-media-native-card-layer");
          if (isKnownCard || looksLikeCardContent) {
            el.classList.add("hb-media-native-card-popup");
          }

          // If the card is rendered in a portal with its own stacking context,
          // the card's z-index cannot escape that parent. Lift the nearest
          // portal/menu ancestors as well, but stop before normal page layout.
          let parent = el.parentElement;
          while (parent && parent !== document.body && parent !== document.documentElement) {
            if (
              parent.id === "d-menu-portals" ||
              parent.classList?.contains("d-menu-portals") ||
              parent.classList?.contains("fk-d-menu-modal") ||
              parent.classList?.contains("fk-d-menu-content") ||
              parent.classList?.contains("floating-ui-portal") ||
              parent.classList?.contains("ember-basic-dropdown-content")
            ) {
              parent.classList.add("hb-media-native-card-layer");
            }
            parent = parent.parentElement;
          }
        });
      } catch {
        // ignore
      }
    };

    apply();
    window.requestAnimationFrame?.(apply);
    setTimeout(apply, 25);
    setTimeout(apply, 100);
    setTimeout(apply, 300);

    try {
      if (window.MutationObserver && !this._nativeCardLayerObserver) {
        this._nativeCardLayerObserver = new MutationObserver(apply);
        this._nativeCardLayerObserver.observe(document.body, {
          childList: true,
          subtree: true,
        });

        this._nativeCardLayerTimer = setTimeout(() => {
          this._nativeCardLayerObserver?.disconnect?.();
          this._nativeCardLayerObserver = null;
          this._nativeCardLayerTimer = null;
        }, 1500);
      }
    } catch {
      // ignore
    }
  }

  get isMine() {
    return this.activeTab === "mine";
  }

  get canViewMedia() {
    if (!this.mediaConfigLoaded) return false;
    return this.permissions?.can_view !== false;
  }

  get canUploadMedia() {
    if (!this.mediaConfigLoaded) return false;
    return this.permissions?.can_upload !== false;
  }

  get viewAccessDenied() {
    return this.mediaConfigLoaded && this.permissions?.can_view === false;
  }

  get uploadAccessDenied() {
    return this.mediaConfigLoaded && this.permissions?.can_upload === false && this.permissions?.can_view !== false;
  }

  get viewerGroupsLabel() {
    return accessGroupsLabel(this.permissions?.viewer_groups || []);
  }

  get uploaderGroupsLabel() {
    return accessGroupsLabel(this.permissions?.uploader_groups || []);
  }

  get accessBlockedByStaff() {
    return this.permissions?.view_blocked === true || this.permissions?.access_blocked === true;
  }

  get uploadBlockedByStaff() {
    return this.permissions?.upload_blocked === true || this.permissions?.upload_only_blocked === true;
  }

  get viewAccessHeading() {
    const key = this.accessBlockedByStaff
      ? "media_gallery_blocked_view_title"
      : "media_gallery_view_restricted_title";
    const fallback = this.accessBlockedByStaff
      ? DEFAULT_BLOCKED_VIEW_TITLE
      : DEFAULT_VIEW_RESTRICTED_TITLE;

    return siteSettingText(this.siteSettings, key, fallback, {
      maxLength: MAX_ACCESS_MESSAGE_TITLE_LENGTH,
    });
  }

  get uploadAccessHeading() {
    const key = this.uploadBlockedByStaff
      ? "media_gallery_blocked_upload_title"
      : "media_gallery_upload_restricted_title";
    const fallback = this.uploadBlockedByStaff
      ? DEFAULT_BLOCKED_UPLOAD_TITLE
      : DEFAULT_UPLOAD_RESTRICTED_TITLE;

    return siteSettingText(this.siteSettings, key, fallback, {
      maxLength: MAX_ACCESS_MESSAGE_TITLE_LENGTH,
    });
  }

  get viewAccessMessage() {
    if (this.accessBlockedByStaff) {
      return siteSettingText(
        this.siteSettings,
        "media_gallery_blocked_view_message",
        DEFAULT_BLOCKED_VIEW_MESSAGE,
        { maxLength: MAX_ACCESS_MESSAGE_BODY_LENGTH }
      );
    }

    if ((this.permissions?.viewer_groups || []).length) {
      return accessMessage(
        this.siteSettings,
        "media_gallery_view_restricted_message",
        DEFAULT_VIEW_RESTRICTED_MESSAGE,
        this.viewerGroupsLabel
      );
    }

    return siteSettingText(
      this.siteSettings,
      "media_gallery_view_restricted_no_groups_message",
      DEFAULT_VIEW_RESTRICTED_NO_GROUPS_MESSAGE,
      { maxLength: MAX_ACCESS_MESSAGE_BODY_LENGTH }
    );
  }

  get uploadAccessMessage() {
    if (this.uploadBlockedByStaff) {
      return siteSettingText(
        this.siteSettings,
        "media_gallery_blocked_upload_message",
        DEFAULT_BLOCKED_UPLOAD_MESSAGE,
        { maxLength: MAX_ACCESS_MESSAGE_BODY_LENGTH }
      );
    }

    if ((this.permissions?.uploader_groups || []).length) {
      return accessMessage(
        this.siteSettings,
        "media_gallery_upload_restricted_message",
        DEFAULT_UPLOAD_RESTRICTED_MESSAGE,
        this.uploaderGroupsLabel
      );
    }

    return siteSettingText(
      this.siteSettings,
      "media_gallery_upload_restricted_no_groups_message",
      DEFAULT_UPLOAD_RESTRICTED_NO_GROUPS_MESSAGE,
      { maxLength: MAX_ACCESS_MESSAGE_BODY_LENGTH }
    );
  }

  get uploadButtonTitle() {
    return this.uploadAccessDenied ? this.uploadAccessMessage : "";
  }

  get totalPages() {
    const pp = this.perPage || 1;
    return Math.max(1, Math.ceil((this.total || 0) / pp));
  }

  get hasPrev() {
    return this.page > 1;
  }

  get hasNext() {
    return this.page < this.totalPages;
  }

  get activeSearchQuery() {
    return normalizedSearchQuery(this.q);
  }

  get normalizedUploaderFilter() {
    return normalizeUsernameFilter(this.uploader);
  }

  get uploaderAutocompleteReady() {
    return this.normalizedUploaderFilter.length >= UPLOADER_SUGGEST_MIN_LENGTH;
  }

  get normalizedSortBy() {
    return normalizeSortValue(this.sortBy);
  }

  get hasActiveFilters() {
    return !!(
      this.activeSearchQuery ||
      this.normalizedUploaderFilter ||
      this.mediaType ||
      this.gender ||
      this.status ||
      this.tagsSelected?.length ||
      this.normalizedSortBy !== DEFAULT_SORT_BY
    );
  }

  get emptyResultsMessage() {
    if (this.isMine && this.hasActiveFilters) {
      return I18n.t("media_gallery.no_results_mine_filtered");
    }

    if (this.isMine) {
      return I18n.t("media_gallery.no_results_mine");
    }

    if (this.hasActiveFilters) {
      return I18n.t("media_gallery.no_results_filtered");
    }

    return I18n.t("media_gallery.no_results");
  }

  @action
  onRouteUploaderChange() {
    // The route component is reused for query-param-only transitions. Apply
    // the new uploader instead of leaving the previous (unfiltered) results.
    const uploader = normalizeUsernameFilter(this.args.routeUploader);
    if (uploader === this.normalizedUploaderFilter) return;

    // A user-card link contains only an uploader. Restore the destination
    // URL state so previous search terms, tabs and tags do not stay active.
    this.restoreStateFromUrl();
    this.uploader = uploader;
    this.uploaderSuggestions = [];
    this.uploaderSuggestionsOpen = false;
    this._clearUploaderSuggestTimer();

    // Initial loading will use the updated filter itself.
    if (this.mediaConfigLoaded && !this.viewAccessDenied) {
      this.refresh();
    }
  }

  restoreStateFromUrl() {
    if (typeof window === "undefined") return;

    let params;
    try {
      params = new URLSearchParams(window.location.search || "");
    } catch {
      return;
    }

    const tab = String(params.get("tab") || "").trim();
    this.activeTab = tab === "mine" ? "mine" : "all";
    this.page = parseBoundedInteger(params.get("page"), { defaultValue: 1, min: 1, max: 100000 });
    this.perPage = parseBoundedInteger(params.get("per_page"), {
      defaultValue: 20,
      min: 1,
      max: 50,
      allowedValues: PER_PAGE_VALUES,
    });
    this.q = normalizePlainTextForTyping(params.get("q"), {
      maxLength: MAX_SEARCH_LENGTH,
      allowNewlines: false,
    });
    // The controller's registered query param also survives SPA navigation.
    // Keep the existing URL parser as a fallback for direct links/aliases.
    this.uploader = normalizeUsernameFilter(
      params.get("uploader") || params.get("username") || this.args.routeUploader
    );
    this.mediaType = pickAllowedValue(params.get("media_type"), MEDIA_TYPE_FILTER_VALUES, "");
    this.gender = pickAllowedValue(params.get("gender"), GENDER_FILTER_VALUES, "");
    this.status = this.activeTab === "mine" ? pickAllowedValue(params.get("status"), STATUS_FILTER_VALUES, "") : "";
    this.sortBy = normalizeSortValue(params.get("sort"));

    const rawTags = String(params.get("tags") || "");
    this.tagsSelected = uniqStrings(
      rawTags
        .split(",")
        .map((t) => normalizeTagValue(t))
        .filter(Boolean)
    );

    const deepLink = this._mediaDeepLinkFromParams(params);
    if (deepLink) {
      this._setPendingMediaDeepLink(deepLink.publicId, deepLink.commentId);
    }
  }

  _searchParamsFromUrlLike(urlLike) {
    if (!urlLike) return null;

    try {
      const base = typeof window !== "undefined" ? window.location.origin : "https://example.com";
      return new URL(String(urlLike), base).searchParams;
    } catch {
      return null;
    }
  }

  _mediaDeepLinkFromParams(params) {
    if (!params) return null;

    const publicId = normalizePlainTextForSubmit(params.get("media"), {
      maxLength: 120,
      allowNewlines: false,
    });
    if (!publicId) return null;

    const rawComment = parseInt(params.get("comment"), 10);
    const commentId = Number.isFinite(rawComment) && rawComment > 0 ? rawComment : null;

    return { publicId, commentId };
  }

  _currentMediaDeepLinkFromUrl() {
    const candidates = [];

    try {
      const qp = this.router?.currentRoute?.queryParams;
      if (qp && typeof qp === "object") {
        const params = new URLSearchParams();
        if (qp.media) params.set("media", qp.media);
        if (qp.comment) params.set("comment", qp.comment);
        candidates.push(params);
      }
    } catch {
      // ignore
    }

    try {
      candidates.push(this._searchParamsFromUrlLike(this.router?.currentURL));
    } catch {
      // ignore
    }

    try {
      if (typeof window !== "undefined") {
        candidates.push(this._searchParamsFromUrlLike(window.location.href));
      }
    } catch {
      // ignore
    }

    for (const params of candidates) {
      const parsed = this._mediaDeepLinkFromParams(params);
      if (parsed) return parsed;
    }

    return null;
  }

  _setPendingMediaDeepLink(publicId, commentId = null) {
    const pid = normalizePlainTextForSubmit(publicId, { maxLength: 120, allowNewlines: false });
    if (!pid) return false;

    const cid = Number(commentId) || null;
    this._pendingOpenPublicId = pid;
    this._pendingOpenCommentId = cid && cid > 0 ? cid : null;
    return true;
  }

  _deepLinkKey(publicId, commentId = null) {
    const pid = String(publicId || "").trim();
    const cid = Number(commentId) || 0;
    return pid ? `${pid}:${cid > 0 ? cid : ""}` : "";
  }

  _handleUrlMediaDeepLink({ fromRouteChange = false } = {}) {
    const link = this._currentMediaDeepLinkFromUrl();
    if (!link?.publicId) return false;

    const key = this._deepLinkKey(link.publicId, link.commentId);
    const alreadyOpen =
      this.previewOpen &&
      this.previewItem?.public_id === link.publicId &&
      (!link.commentId || Number(this.highlightedCommentId) === Number(link.commentId));

    if (alreadyOpen && this._lastHandledDeepLinkKey === key) {
      return true;
    }

    this._setPendingMediaDeepLink(link.publicId, link.commentId);

    if (this.mediaConfigLoaded && !this.loading) {
      // Run asynchronously so route/query-param updates can finish first.
      Promise.resolve().then(() => this._openPendingMediaDeepLink({ fromRouteChange }));
    }

    return true;
  }

  _clearMediaDeepLinkFromUrl() {
    if (typeof window === "undefined" || !window.history?.replaceState) return;

    let url;
    try {
      url = new URL(window.location.href);
    } catch {
      return;
    }

    if (!url.searchParams.has("media") && !url.searchParams.has("comment")) return;

    const currentPublicId = String(this.previewItem?.public_id || "").trim();
    const linkedPublicId = String(url.searchParams.get("media") || "").trim();
    if (currentPublicId && linkedPublicId && currentPublicId !== linkedPublicId) return;

    url.searchParams.delete("media");
    url.searchParams.delete("comment");

    const nextUrl = url.pathname + (url.search || "") + (url.hash || "");
    const currentUrl = window.location.pathname + (window.location.search || "") + (window.location.hash || "");
    if (nextUrl !== currentUrl) {
      window.history.replaceState(window.history.state, "", nextUrl);
    }
  }

  updateUrlState() {
    if (typeof window === "undefined" || !window.history?.replaceState) return;

    let url;
    try {
      url = new URL(window.location.href);
    } catch {
      return;
    }

    const params = new URLSearchParams();

    if (this.activeTab === "mine") params.set("tab", "mine");
    if (this.page > 1) params.set("page", String(this.page));
    if (this.perPage !== 20) params.set("per_page", String(this.perPage));

    const q = this.activeSearchQuery;
    if (q) params.set("q", q);
    const uploader = this.normalizedUploaderFilter;
    if (uploader) params.set("uploader", uploader);
    if (this.mediaType) params.set("media_type", this.mediaType);
    if (this.gender) params.set("gender", this.gender);
    if (this.activeTab === "mine" && this.status) params.set("status", this.status);

    const tags = uniqStrings((this.tagsSelected || []).map((t) => normalizeTagValue(t)).filter(Boolean));
    if (tags.length) params.set("tags", tags.join(","));

    const sort = this.normalizedSortBy;
    if (sort !== DEFAULT_SORT_BY) params.set("sort", sort);

    const nextSearch = params.toString();
    const nextUrl = url.pathname + (nextSearch ? "?" + nextSearch : "") + (url.hash || "");
    const currentUrl = url.pathname + (url.search || "") + (url.hash || "");

    if (nextUrl !== currentUrl) {
      window.history.replaceState(window.history.state, "", nextUrl);
    }
  }

  get allowedTags() {
    const raw = this.siteSettings?.media_gallery_allowed_tags;
    return uniqStrings(normalizeListSetting(raw).map((t) => normalizeTagValue(t)).filter(Boolean));
  }

  get blurredThumbnailTags() {
    const raw = this.siteSettings?.media_gallery_blurred_thumbnail_tags;
    return uniqStrings(normalizeListSetting(raw).map((t) => normalizeTagValue(t)).filter(Boolean));
  }

  _shouldBlurThumbnail(item, mediaType = null) {
    const mt = mediaType || this._normalizeMediaType(item?.media_type || item?.type || item?.mediaType);
    if (mt !== "image" && mt !== "video") return false;

    const forcedBlur = item?.force_blur_thumbnail;
    const forcedBlurValue = String(forcedBlur ?? "").trim().toLowerCase();
    if (forcedBlur === true || forcedBlur === 1 || forcedBlurValue === "true" || forcedBlurValue === "1") {
      return true;
    }

    const blurTags = this.blurredThumbnailTags;
    if (!blurTags.length) return false;

    const blurTagSet = new Set(blurTags.map((t) => String(t || "").toLowerCase()));
    const itemTags = normalizeListSetting(item?.tags || [])
      .map((t) => normalizeTagValue(t))
      .filter(Boolean);

    return itemTags.some((tag) => blurTagSet.has(tag));
  }

  get uploadTermsUrl() {
    return normalizeSafeLinkUrl(this.siteSettings?.media_gallery_upload_terms_url);
  }

  get mediaLibraryNoticeEnabled() {
    return settingEnabled(this.siteSettings?.media_gallery_library_notice_enabled, true);
  }

  get mediaLibraryNoticeTitle() {
    const raw = this.siteSettings?.media_gallery_library_notice_title;
    return normalizeNoticeText(raw == null ? DEFAULT_LIBRARY_NOTICE_TITLE : raw, {
      maxLength: MAX_LIBRARY_NOTICE_TITLE_LENGTH,
    });
  }

  get mediaLibraryNoticeBody() {
    const raw = this.siteSettings?.media_gallery_library_notice_body;
    return normalizeNoticeText(raw == null ? DEFAULT_LIBRARY_NOTICE_BODY : raw, {
      maxLength: MAX_LIBRARY_NOTICE_BODY_LENGTH,
    });
  }

  get mediaLibraryNoticeLinkText() {
    const raw = this.siteSettings?.media_gallery_library_notice_link_text;
    return (
      normalizeNoticeText(raw == null ? DEFAULT_LIBRARY_NOTICE_LINK_TEXT : raw, {
        maxLength: MAX_LIBRARY_NOTICE_LINK_TEXT_LENGTH,
      }) || DEFAULT_LIBRARY_NOTICE_LINK_TEXT
    );
  }

  get mediaLibraryNoticeBodyParts() {
    return noticeBodyParts(this.mediaLibraryNoticeBody, this.mediaLibraryNoticeLinkText);
  }

  get mediaLibraryNoticeFallbackLinkText() {
    return `Read the ${this.mediaLibraryNoticeLinkText}.`;
  }

  get showMediaLibraryNotice() {
    if (!this.canViewMedia) return false;
    if (!this.mediaLibraryNoticeEnabled) return false;
    if (!this.uploadTermsUrl) return false;

    return !!this.mediaLibraryNoticeTitle || !!this.mediaLibraryNoticeBody;
  }

  get uploadSubmitDisabled() {
    if (!this.canUploadMedia) return true;
    if (this.uploadBusy) return true;
    if (!this.uploadFile) return true;
    if (!normalizePlainTextForSubmit(this.uploadTitle, { maxLength: MAX_TITLE_LENGTH })) return true;
    if (!this.uploadGender) return true;
    if (!this.uploadAuthorized) return true;
    return false;
  }

  get uploadProgressVisible() {
    return this.uploadBusy && !!this.uploadProgressText;
  }

  get uploadProgressStyle() {
    const pct = Math.max(0, Math.min(100, Number(this.uploadProgressPercent || 0)));
    return htmlSafe(`width: ${pct}%;`);
  }

  get canCancelChunkedUpload() {
    return this.uploadBusy && !!this.chunkedUploadSessionId && !this.chunkedUploadCancelling;
  }

  get editSubmitDisabled() {
    if (this.editBusy) return true;
    if (!normalizePlainTextForSubmit(this.editTitle, { maxLength: MAX_TITLE_LENGTH })) return true;
    if (!this.editGender) return true;
    return false;
  }

  get isVideoUploadSelected() {
    const f = this.uploadFile;
    if (!f) return false;
    const type = String(f.type || "").toLowerCase();
    if (type.startsWith("video/")) return true;
    const name = String(f.name || "").toLowerCase();
    return /\.(mp4|m4v|webm|mkv)$/i.test(name);
  }

  get isImageUploadSelected() {
    const f = this.uploadFile;
    if (!f) return false;
    const type = String(f.type || "").toLowerCase();
    if (type.startsWith("image/")) return true;
    const name = String(f.name || "").toLowerCase();
    return /\.(jpg|jpeg|png|webp|gif|bmp|tif|tiff|avif)$/i.test(name);
  }

  get isWatermarkableUploadSelected() {
    return this.isVideoUploadSelected || this.isImageUploadSelected;
  }

  get isAudioUploadSelected() {
    const f = this.uploadFile;
    if (!f) return false;
    const type = String(f.type || "").toLowerCase();
    if (type.startsWith("audio/")) return true;
    const name = String(f.name || "").toLowerCase();
    return /\.(mp3|m4a|aac|wav|ogg|flac)$/i.test(name);
  }

  get watermarkUiVisible() {
    // NOTE: watermarking is currently applied server-side to processed video/image outputs.
    // We still show the controls as soon as watermarking is enabled so admins/users
    // can see the option immediately, even before selecting a file.
    return !!(
      this.watermarkConfig?.enabled &&
      (this.watermarkConfig.user_can_toggle || this.watermarkConfig.user_can_choose_preset)
    );
  }

  get watermarkUiDisabled() {
    // If a non-visual file is selected, keep the UI visible but disable controls to
    // avoid the impression watermark will apply to audio/other types.
    if (!this.uploadFile) return false;
    return !this.isWatermarkableUploadSelected;
  }

  get watermarkCanToggle() {
    return !!(this.watermarkConfig?.enabled && this.watermarkConfig.user_can_toggle);
  }

  get uploadPolicyAllowedExtensions() {
    return this.uploadPolicy?.allowed_extensions || {};
  }

  inferUploadMediaType(file = this.uploadFile) {
    return inferUploadMediaTypeFromFile(file, this.uploadPolicy);
  }

  async validateUploadFileBeforeSend() {
    const file = this.uploadFile;
    if (!file) return null;

    const mediaType = this.inferUploadMediaType(file);
    if (!mediaType) {
      return buildUnsupportedFileTypeMessage(file, this.uploadPolicy);
    }

    const ext = fileExtension(file);
    const allowedExtensions = this.uploadPolicyAllowedExtensions?.[mediaType] || [];
    if (ext && allowedExtensions.length && !allowedExtensions.includes(ext)) {
      return buildUnsupportedExtensionMessage(file, mediaType, allowedExtensions);
    }

    const sizeBytes = Number(file.size || 0);
    const candidates = [];

    const siteMaxMb = Number(this.uploadPolicy?.site_max_upload_mb || 0);
    if (siteMaxMb > 0) {
      candidates.push({ scope: "site", maxMb: siteMaxMb });
    }

    const pluginMaxMb = Number(this.uploadPolicy?.plugin_max_upload_mb || 0);
    if (pluginMaxMb > 0) {
      candidates.push({ scope: "plugin", maxMb: pluginMaxMb });
    }

    const typeMaxMb = Number(this.uploadPolicy?.type_max_upload_mb?.[mediaType] || 0);
    if (typeMaxMb > 0) {
      candidates.push({ scope: mediaType, maxMb: typeMaxMb });
    }

    if (candidates.length) {
      const limiting = candidates.sort((a, b) => a.maxMb - b.maxMb)[0];
      if (sizeBytes > limiting.maxMb * BYTES_PER_MB) {
        if (limiting.scope === "site") {
          return buildSiteUploadTooLargeMessage(file, limiting.maxMb);
        }
        if (limiting.scope === "plugin") {
          return buildPluginUploadTooLargeMessage(file, limiting.maxMb);
        }
        return buildTypeUploadTooLargeMessage(file, mediaType, limiting.maxMb);
      }
    }

    const maxDurationSeconds = Number(this.uploadPolicy?.duration_limits_seconds?.[mediaType] || 0);
    if (maxDurationSeconds > 0 && ["video", "audio"].includes(mediaType)) {
      const actualDurationSeconds = await probeLocalMediaDuration(file, mediaType);
      if (Number.isFinite(actualDurationSeconds) && actualDurationSeconds > maxDurationSeconds) {
        return buildDurationTooLongMessage(mediaType, actualDurationSeconds, maxDurationSeconds);
      }
    }

    return null;
  }

  friendlyUploadErrorMessage(error) {
    const response = error?.jqXHR?.responseJSON || {};
    const status = Number(error?.jqXHR?.status || 0);
    const errorCode = String(response?.error_code || "").trim();
    const details = response?.details || {};
    const rawErrors = Array.isArray(response?.errors) ? response.errors.filter(Boolean) : [];
    const joinedErrors = rawErrors.join(", " ).trim();
    const validationDetails = Array.isArray(details?.details) ? details.details.filter(Boolean) : [];

    if (status === 413) {
      const siteMaxMb = Number(this.uploadPolicy?.site_max_upload_mb || 0);
      const actualBytes = Number(this.uploadFile?.size || 0);
      const siteMaxBytes = siteMaxMb > 0 ? siteMaxMb * BYTES_PER_MB : 0;

      if (siteMaxBytes > 0 && actualBytes > siteMaxBytes) {
        return buildSiteUploadTooLargeMessage(this.uploadFile, siteMaxMb);
      }

      return "The upload request was rejected before it could be processed. If this site is behind a proxy such as Cloudflare, enable chunked uploads or use a smaller file.";
    }

    if (joinedErrors && (!errorCode || joinedErrors !== errorCode)) {
      return joinedErrors;
    }

    switch (errorCode) {
      case "title_required":
        return I18n.t("media_gallery.errors.missing_title");
      case "gender_required":
        return I18n.t("media_gallery.errors.missing_gender");
      case "authorization_required":
        return this.uploadTermsUrl
          ? I18n.t("media_gallery.errors.missing_authorization_with_terms")
          : I18n.t("media_gallery.errors.missing_authorization");
      case "upload_not_found":
        return "The uploaded file could not be found anymore. Please upload it again.";
      case "upload_not_owned":
        return "You can only register your own uploads.";
      case "invalid_upload_id":
        return "The upload reference is invalid. Please upload the file again.";
      case "chunked_uploads_disabled":
        return "Large-file upload support is currently disabled. Refresh the page and try again, or use a smaller file.";
      case "too_many_active_upload_sessions":
        return joinedErrors || "Too many large uploads are already active for your account. Please wait or cancel another upload first.";
      case "too_many_global_upload_sessions":
        return joinedErrors || "The server is already handling the maximum number of large uploads. Please wait and try again.";
      case "chunked_upload_temp_storage_limit_reached":
        return joinedErrors || "The server is temporarily low on upload workspace. Please wait and try again.";
      case "upload_session_busy":
        return joinedErrors || "This upload is already being finalized. Please wait a moment and try again.";
      case "upload_session_expired":
      case "upload_session_not_found":
        return joinedErrors || "The large upload session expired. Please start the upload again.";
      case "missing_upload_chunks":
      case "assembled_file_size_mismatch":
        return joinedErrors || "The large upload was incomplete. Please try again.";
      case "chunk_too_large":
        return joinedErrors || "One upload chunk was too large. Please contact staff to check the chunk size setting.";
      case "chunk_upload_failed":
      case "chunked_upload_start_failed":
      case "chunked_upload_complete_failed":
      case "discourse_upload_failed":
        return joinedErrors || "The large file upload could not be completed. Please try again.";
      case "forbidden":
        return joinedErrors || "The upload request was rejected. Please refresh the page and try again.";
      case "unsupported_file_type":
        return joinedErrors || buildUnsupportedFileTypeMessage(this.uploadFile, this.uploadPolicy);
      case "unsupported_file_extension":
        return joinedErrors || buildUnsupportedExtensionMessage(this.uploadFile, details?.media_type, details?.allowed_extensions);
      case "upload_too_large":
        return joinedErrors || buildPluginUploadTooLargeMessage(this.uploadFile, details?.max_mb || this.uploadPolicy?.plugin_max_upload_mb || 0);
      case "video_too_large":
      case "audio_too_large":
      case "image_too_large":
        return joinedErrors || buildTypeUploadTooLargeMessage(this.uploadFile, details?.media_type || errorCode.replace(/_too_large$/, ""), details?.max_mb || this.uploadPolicy?.type_max_upload_mb?.[details?.media_type]);
      case "video_too_long":
      case "audio_too_long":
        return joinedErrors || buildDurationTooLongMessage(details?.media_type || errorCode.replace(/_too_long$/, ""), details?.actual_seconds, details?.max_seconds);
      case "validation_error":
        return validationDetails.length ? validationDetails.join(", ") : joinedErrors || "The media item could not be saved. Please check the form and try again.";
      case "private_storage_unavailable":
        return joinedErrors || "Private storage is currently unavailable. Please try again later.";
      case "internal_error":
        return "Something went wrong while creating the media item. Please try again.";
      default:
        if ((status === 403 || status === 404) && !errorCode) {
          return "The upload request was rejected. Please refresh the page and try again, or contact staff if this keeps happening.";
        }
        return joinedErrors || error?.message || I18n.t("media_gallery.errors.create_failed");
    }
  }

  get watermarkCanChoosePreset() {
    return !!(this.watermarkConfig?.enabled && this.watermarkConfig.user_can_choose_preset);
  }

  get watermarkPresets() {
    const wm = this.watermarkConfig || {};

    // Newer plugin versions: `choices` is a simple list of watermark text templates.
    // Older plugin versions: `presets` is an array of { id, label }.
    let list = [];
    if (Array.isArray(wm.choices) && wm.choices.length) {
      list = wm.choices
        .map((c) => {
          if (typeof c === "string") {
            const v = c.trim();
            return { id: v, label: v };
          }
          const v = String(c?.value || "").trim();
          const l = String(c?.label || c?.value || "").trim();
          return { id: v, label: l };
        })
        .filter((x) => x.id);
    } else if (Array.isArray(wm.presets) && wm.presets.length) {
      list = wm.presets
        .map((p) => ({
          id: String(p?.id || "").trim(),
          label: String(p?.label || p?.id || "").trim(),
        }))
        .filter((x) => x.id);
    }

    // Make sure placeholders like {{username}} are user-friendly in the UI.
    const out = [];
    const seen = new Set();
    for (const opt of list) {
      if (!opt?.id) continue;
      if (seen.has(opt.id)) continue;
      seen.add(opt.id);

      out.push({
        id: opt.id,
        label: this._renderWatermarkDisplay(opt.label || opt.id),
      });
    }
    return out;
  }

  get watermarkDefaultLabel() {
    const wm = this.watermarkConfig || {};
    const direct = typeof wm?.default_choice === "object" ? wm?.default_choice?.label : null;
    if (direct) return this._renderWatermarkDisplay(direct);

    const id =
      (typeof wm?.default_choice === "string" ? wm.default_choice : wm?.default_choice?.value) ||
      wm?.default_preset_id;
    if (!id) return null;

    const found = (this.watermarkPresets || []).find((p) => String(p?.id) === String(id));
    return found?.label || this._renderWatermarkDisplay(String(id));
  }

  _renderWatermarkDisplay(raw) {
    const s = String(raw || "");
    if (!s) return "";

    const username = String(this.currentUser?.username || "username");
    const userId = String(this.currentUser?.id || "user_id");

    // Support both modern placeholders and a couple of legacy ones.
    let out = s;
    out = out.split("{{username}}").join(username);
    out = out.split("{{user_id}}").join(userId);
    out = out.split("@{{username}}").join(`@${username}`);
    out = out.split("@{{user_id}}").join(`@${userId}`);
    out = out.split("@username").join(`@${username}`);
    out = out.split("@user_id").join(`@${userId}`);
    out = out.replace(/\s+/g, " ").trim();
    return out;
  }

  // -----------------------
  // Formatting (UI)
  // -----------------------
  formatDuration(seconds) {
    return formatDurationSeconds(seconds);
  }

  // Like the general formatter, but returns 0:00 instead of blank for 0.
  formatPlaybackTime(seconds) {
    const out = formatDurationSeconds(seconds);
    return out || "0:00";
  }

  formatCreatedAt(iso) {
    return formatDateShort(iso);
  }

  cleanUsername(username) {
    const u = (username || "").trim();
    return u.startsWith("@") ? u.slice(1) : u;
  }

  prettyMediaType(mediaType) {
    const t = String(mediaType || "").trim();
    if (!t) return "";
    return t.charAt(0).toUpperCase() + t.slice(1);
  }

  prettyGender(gender) {
    const g = String(gender || "").trim().toLowerCase();
    if (!g) return "";

    const key = `media_gallery.genders.${g}`;
    let label = null;

    try {
      if (I18n?.exists?.(key)) {
        label = I18n.t(key);
      }
    } catch {
      // ignore and use fallback below
    }

    if (!label || label === key || String(label).trim().toLowerCase() === g) {
      label = GENDER_LABEL_FALLBACKS[g] || g;
    }

    return stripLeadingDecorations(label);
  }
  // -----------------------
  // Multi-select suggestions
  // -----------------------
  get filterTagSuggestions() {
    const q = (this.filterTagsQuery || "").trim().toLowerCase();
    const selected = new Set((this.tagsSelected || []).map((t) => String(t).toLowerCase()));

    if (this.allowedTags.length) {
      return this.allowedTags
        .filter((t) => !selected.has(String(t).toLowerCase()))
        .filter((t) => (q ? String(t).toLowerCase().includes(q) : true))
        .slice(0, 50);
    }

    if (!q) return [];
    if (selected.has(q)) return [];
    return [this.filterTagsQuery.trim()];
  }

  get uploadTagSuggestions() {
    const q = (this.uploadTagsQuery || "").trim().toLowerCase();
    const selected = new Set((this.uploadTagsSelected || []).map((t) => String(t).toLowerCase()));

    if (this.allowedTags.length) {
      return this.allowedTags
        .filter((t) => !selected.has(String(t).toLowerCase()))
        .filter((t) => (q ? String(t).toLowerCase().includes(q) : true))
        .slice(0, 50);
    }

    if (!q) return [];
    if (selected.has(q)) return [];
    return [this.uploadTagsQuery.trim()];
  }

  get editTagSuggestions() {
    const q = (this.editTagsQuery || "").trim().toLowerCase();
    const selected = new Set((this.editTagsSelected || []).map((t) => String(t).toLowerCase()));

    if (this.allowedTags.length) {
      return this.allowedTags
        .filter((t) => !selected.has(String(t).toLowerCase()))
        .filter((t) => (q ? String(t).toLowerCase().includes(q) : true))
        .slice(0, 50);
    }

    if (!q) return [];
    if (selected.has(q)) return [];
    return [this.editTagsQuery.trim()];
  }

  // -----------------------
  // Document click (close menus)
  // -----------------------
  onDocumentClick(e) {
    const el = e?.target;
    if (!el?.closest) return;

    const inside = el.closest("[data-hb-ms]");
    if (!inside) {
      this.filterTagsOpen = false;
      this.uploadTagsOpen = false;
      this.editTagsOpen = false;
      this.uploaderSuggestionsOpen = false;
    }
  }

  // -----------------------
  // Best-effort shortcut blocking (preview modal)
  // -----------------------
  onDocumentKeydown(e) {
    if (!this.previewOpen) return;

    // Do not interfere with typing in form fields.
    const t = e?.target;
    const tag = (t?.tagName || "").toLowerCase();
    const isEditable = tag === "input" || tag === "textarea" || t?.isContentEditable;
    if (isEditable) return;

    // ESC should exit pseudo-fullscreen (our CSS-based fullscreen fallback)
    if (e?.key === "Escape" && this.previewPseudoFullscreen) {
      e?.preventDefault?.();
      e?.stopPropagation?.();
      this.previewPseudoFullscreen = false;
      // Re-measure to restore normal sizing
      setTimeout(() => this._schedulePreviewMeasure(), 50);
      return false;
    }

    const key = String(e?.key || "").toLowerCase();

    // F12
    const isF12 = e?.key === "F12" || e?.keyCode === 123;

    // Ctrl/Cmd + Shift + (I/J/C/K) are common devtools shortcuts (Chrome/Edge/Firefox).
    const ctrlOrCmd = !!(e?.ctrlKey || e?.metaKey);
    const isCtrlShiftDevtools = ctrlOrCmd && !!e?.shiftKey && ["i", "j", "c", "k"].includes(key);

    // Cmd + Option + (I/J/C) (macOS)
    const isCmdOptDevtools = !!e?.metaKey && !!e?.altKey && ["i", "j", "c"].includes(key);

    if (isF12 || isCtrlShiftDevtools || isCmdOptDevtools) {
      e?.preventDefault?.();
      e?.stopPropagation?.();
      return false;
    }

    return true;
  }

  // -----------------------
  // Polling
  // -----------------------
  stopPolling() {
    if (this._pollTimer) {
      clearTimeout(this._pollTimer);
      this._pollTimer = null;
    }
  }

  schedulePollingIfNeeded() {
    this.stopPolling();

    if (!this.isMine) return;

    const hasInFlight = (this.items || []).some((i) => isProcessingStatus(i?.status));
    if (!hasInFlight) return;

    this._pollTimer = setTimeout(() => {
      this.refresh({ silent: true });
    }, 4000);
  }

  // -----------------------
  // Client-side filtering helpers
  // -----------------------
  _normalizeTags(tags) {
    return (tags || []).map((t) => String(t || "").trim().toLowerCase()).filter(Boolean);
  }

  _itemHasAllTags(item, selectedTagsLower) {
    if (!selectedTagsLower?.length) return true;
    const itemTags = this._normalizeTags(item?.tags || []);
    if (!itemTags.length) return false;
    return selectedTagsLower.every((t) => itemTags.includes(t));
  }

  _applyClientFilters(media) {
    let out = [...(media || [])];

    // Server-side filters *should* handle these, but we apply them again client-side
    // so "my uploads" remains consistent even if the endpoint ignores some params.
    if (this.mediaType) {
      out = out.filter((m) => String(m?.media_type || "") === String(this.mediaType));
    }

    if (this.gender) {
      out = out.filter((m) => String(m?.gender || "") === String(this.gender));
    }

    if (this.isMine && this.status) {
      out = out.filter((m) => String(m?.status || "") === String(this.status));
    }

    const selectedTagsLower = this._normalizeTags(uniqStrings(this.tagsSelected || []));
    if (selectedTagsLower.length) {
      out = out.filter((m) => this._itemHasAllTags(m, selectedTagsLower));
    }

    // Text query is intentionally client-side only (current page).
    // Multiple words are treated as AND terms across title + description.
    // Example: "red dress" matches items that contain both "red" and "dress",
    // even if one term is in the title and the other is in the description.
    const terms = searchTerms(this.q);
    if (terms.length) {
      out = out.filter((m) => {
        const haystack = `${m.title || ""} ${m.description || ""}`.toLowerCase();
        return terms.every((term) => haystack.includes(term));
      });
    }

    const uploader = this.normalizedUploaderFilter.toLowerCase();
    if (uploader) {
      out = out.filter((m) => String(m?.uploader_username || "").toLowerCase() === uploader);
    }

    return out;
  }

  async _fetchWithTagFallback(endpoint, data, tags) {
    // Some backends crash (500) when tags are passed as an array parameter.
    // We first try sending tags as a single string (comma-separated). If that
    // still fails with 500, we retry without tags and fall back to client-side
    // filtering (within the returned page) to avoid stale/incorrect UI.
    const baseData = { ...data };

    const tagsString = (tags || []).length ? (tags.length === 1 ? tags[0] : tags.join(",")) : null;

    const endpointKey = String(endpoint || "");

    if (!tagsString || this._tagsBrokenByEndpoint.get(endpointKey)) {
      return await ajax(endpoint, { type: "GET", data: baseData });
    }

    try {
      return await ajax(endpoint, { type: "GET", data: { ...baseData, tags: tagsString } });
    } catch (e) {
      const status = e?.jqXHR?.status;
      if (status === 500) {
        // Retry without tags to avoid breaking search; we will filter client-side.
        this._tagsBrokenByEndpoint.set(endpointKey, true);
        this.noticeMessage =
          "Tag filtering caused a server error. The server will be queried without tags; results are filtered client-side.";
        return await ajax(endpoint, { type: "GET", data: baseData });
      }
      throw e;
    }
  }

  _setNativeSelectValue(el, value) {
    if (!el) return;

    const nextValue = String(value || "");
    if (el.value !== nextValue) {
      el.value = nextValue;
    }
  }

  _syncNativeFilterSelects() {
    this._setNativeSelectValue(this._mediaTypeSelectEl, this.mediaType);
    this._setNativeSelectValue(this._genderSelectEl, this.gender);
  }

  _syncNativeFilterSelectsSoon() {
    if (typeof requestAnimationFrame === "function") {
      requestAnimationFrame(() => this._syncNativeFilterSelects());
    } else {
      setTimeout(() => this._syncNativeFilterSelects(), 0);
    }
  }

  @action
  syncMediaTypeSelect(el) {
    this._mediaTypeSelectEl = el;
    this._setNativeSelectValue(el, this.mediaType);
  }

  @action
  syncGenderSelect(el) {
    this._genderSelectEl = el;
    this._setNativeSelectValue(el, this.gender);
  }

  // -----------------------
  // Tabs / paging
  // -----------------------
  @action
  switchTab(tab) {
    if (this.activeTab === tab) return;
    this.noticeMessage = null;
    this.errorMessage = null;
    this.activeTab = tab === "mine" ? "mine" : "all";
    if (!this.isMine) this.status = "";
    this.page = 1;
    this.updateUrlState();
    this.refresh();
  }

  @action
  goPrev() {
    if (!this.hasPrev) return;
    this.noticeMessage = null;
    this.errorMessage = null;
    this.page = this.page - 1;
    this.updateUrlState();
    this.refresh();
  }

  @action
  goNext() {
    if (!this.hasNext) return;
    this.noticeMessage = null;
    this.errorMessage = null;
    this.page = this.page + 1;
    this.updateUrlState();
    this.refresh();
  }
  
  // -----------------------
  // watermark
  // -----------------------
  @action
  toggleUploadWatermark(e) {
    this.uploadWatermarkEnabled = !!e?.target?.checked;
  }

  @action
  setUploadWatermarkPreset(e) {
    this.uploadWatermarkPresetId = String(e?.target?.value || "");
  }

  // -----------------------
  // Filters
  // -----------------------
  @action setQ(e) { this.q = normalizePlainTextForTyping(e.target.value, { maxLength: MAX_SEARCH_LENGTH, allowNewlines: false }); }

  @action
  setUploader(e) {
    this.uploader = normalizeUsernameFilter(e.target.value);
    this.uploaderSuggestionsOpen = true;

    if (!this.uploaderAutocompleteReady) {
      this._clearUploaderSuggestTimer();
      this.uploaderSuggestions = [];
      this.uploaderSuggestionsLoading = false;
      return;
    }

    this.queueUploaderSuggestions();
  }

  @action
  openUploaderSuggestions() {
    this.uploaderSuggestionsOpen = true;

    if (!this.uploaderAutocompleteReady) {
      this._clearUploaderSuggestTimer();
      this.uploaderSuggestions = [];
      this.uploaderSuggestionsLoading = false;
      return;
    }

    if (!this.uploaderSuggestions.length) {
      this.queueUploaderSuggestions({ immediate: true });
    }
  }

  @action
  selectUploaderSuggestion(user, e) {
    e?.preventDefault?.();
    this.uploader = normalizeUsernameFilter(user?.username || user);
    this.uploaderSuggestionsOpen = false;
  }

  @action
  onUploaderKeydown(e) {
    if (e?.key === "Escape") {
      this.uploaderSuggestionsOpen = false;
    }
  }

  _clearUploaderSuggestTimer() {
    if (this._uploaderSuggestTimer) {
      clearTimeout(this._uploaderSuggestTimer);
      this._uploaderSuggestTimer = null;
    }
  }

  queueUploaderSuggestions({ immediate = false } = {}) {
    this._clearUploaderSuggestTimer();
    const delay = immediate ? 0 : 180;
    this._uploaderSuggestTimer = setTimeout(() => {
      this._uploaderSuggestTimer = null;
      this.loadUploaderSuggestions();
    }, delay);
  }

  async loadUploaderSuggestions() {
    const seq = ++this._uploaderSuggestSeq;
    const q = this.normalizedUploaderFilter;

    if (q.length < UPLOADER_SUGGEST_MIN_LENGTH) {
      this.uploaderSuggestions = [];
      this.uploaderSuggestionsLoading = false;
      return;
    }

    this.uploaderSuggestionsLoading = true;
    try {
      const res = await ajax("/media/users", {
        type: "GET",
        data: { q, limit: UPLOADER_SUGGEST_LIMIT },
      });

      if (seq !== this._uploaderSuggestSeq || this._destroyed) return;
      this.uploaderSuggestions = Array.isArray(res?.users) ? res.users : [];
    } catch {
      if (seq !== this._uploaderSuggestSeq || this._destroyed) return;
      this.uploaderSuggestions = [];
    } finally {
      if (seq === this._uploaderSuggestSeq && !this._destroyed) {
        this.uploaderSuggestionsLoading = false;
      }
    }
  }

  @action setMediaType(e) { this.mediaType = pickAllowedValue(e.target.value, MEDIA_TYPE_FILTER_VALUES, ""); }
  @action setGender(e) { this.gender = pickAllowedValue(e.target.value, GENDER_FILTER_VALUES, ""); }
  @action setStatus(e) { this.status = pickAllowedValue(e.target.value, STATUS_FILTER_VALUES, ""); }
  @action setSortBy(e) { this.sortBy = normalizeSortValue(e.target.value); }

  @action
  setPerPage(e) {
    this.perPage = parseBoundedInteger(e.target.value, {
      defaultValue: 20,
      min: 1,
      max: 50,
      allowedValues: PER_PAGE_VALUES,
    });
  }

  @action
  clearFilters() {
    this.noticeMessage = null;
    this.errorMessage = null;
    this.q = "";
    this.uploader = "";
    this.uploaderSuggestions = [];
    this.uploaderSuggestionsOpen = false;
    this.mediaType = "";
    this.gender = "";
    this.tagsSelected = [];
    this.filterTagsQuery = "";
    this.filterTagsOpen = false;
    this.status = "";
    this.sortBy = DEFAULT_SORT_BY;
    this.page = 1;
    this.updateUrlState();
    this._syncNativeFilterSelectsSoon();
    this.refresh();
  }

  @action
  applyFilters() {
    this.noticeMessage = null;
    this.errorMessage = null;
    this.q = this.activeSearchQuery;
    this.uploader = this.normalizedUploaderFilter;
    this.uploaderSuggestionsOpen = false;
    this.sortBy = this.normalizedSortBy;
    this.page = 1;
    this.updateUrlState();
    this._syncNativeFilterSelectsSoon();
    this.refresh();
  }

  // -----------------------
  // Filter tags multi-select actions
  // -----------------------
  @action
  openFilterTags() {
    this.filterTagsOpen = true;
  }

  @action
  onFilterTagsQuery(e) {
    this.filterTagsQuery = normalizeTagValue(e.target.value);
    this.filterTagsOpen = true;
  }

  @action
  addFilterTag(tag) {
    const t = normalizeTagValue(tag);
    if (!t) return;

    this.tagsSelected = uniqStrings([...(this.tagsSelected || []), t]);
    this.filterTagsQuery = "";
    this.filterTagsOpen = true;
  }

  @action
  removeFilterTag(tag, ev) {
    ev?.stopPropagation?.();
    const t = String(tag || "").trim().toLowerCase();
    this.tagsSelected = (this.tagsSelected || []).filter((x) => String(x).toLowerCase() !== t);
  }

  @action
  onFilterTagsKeydown(e) {
    if (e.key === "Escape") {
      this.filterTagsOpen = false;
      return;
    }

    if (e.key !== "Enter") return;
    e.preventDefault();

    const candidate = normalizeTagValue(this.filterTagsQuery || "");
    if (!candidate) return;

    if (this.allowedTags.length) {
      const match = this.allowedTags.find((x) => String(x).toLowerCase() === candidate.toLowerCase());
      if (match) this.addFilterTag(match);
      return;
    }

    this.addFilterTag(candidate);
  }

  // -----------------------
  // Upload actions
  // -----------------------
  @action
  toggleUpload() {
    if (!this.canUploadMedia) {
      this.showUpload = false;
      this.noticeMessage = this.uploadAccessMessage;
      this.errorMessage = null;
      return;
    }

    this.showUpload = !this.showUpload;
  }

  @action
  onPickFile(e) {
    // Keep a ref to the native file input so we can reliably clear it
    // (otherwise browsers keep showing part of the previous filename).
    this._uploadFileInputEl = e.target;
    const file = e.target.files?.[0];
    this.uploadFile = file || null;
    this.clearUploadFeedback();
    // Intentionally do NOT auto-fill the title with the filename.
    // Filenames are often random hashes; users must provide a descriptive title.
  }

  @action setUploadTitle(e) { this.uploadTitle = normalizePlainTextForTyping(e.target.value, { maxLength: MAX_TITLE_LENGTH, allowNewlines: false }); }
  @action setUploadDescription(e) { this.uploadDescription = normalizePlainTextForTyping(e.target.value, { maxLength: MAX_DESCRIPTION_LENGTH, allowNewlines: true }); }
  @action setUploadGender(e) { this.uploadGender = e.target.value; }
  @action setUploadAuthorized(e) { this.uploadAuthorized = !!e.target.checked; }

  @action
  resetUploadForm() {
    this.uploadFile = null;
    this.uploadTitle = "";
    this.uploadDescription = "";
    this.uploadGender = "";
    this.uploadAuthorized = false;
    this.uploadTagsSelected = [];
    this.uploadTagsQuery = "";
    this.uploadTagsOpen = false;
    this.clearUploadFeedback();

    if (this.watermarkConfig?.enabled) {
      this.uploadWatermarkEnabled = true;
      const dc = this.watermarkConfig?.default_choice;
      this.uploadWatermarkPresetId =
        (typeof dc === "string" ? dc : dc?.value) || this.watermarkConfig?.default_preset_id || "";
    } else {
      this.uploadWatermarkEnabled = true;
      this.uploadWatermarkPresetId = "";
    }

    // Clear native input value so selecting the same file again triggers change
    // and so the browser UI doesn't keep a stale filename.
    try {
      if (this._uploadFileInputEl) {
        this._uploadFileInputEl.value = "";
      }
    } catch {
      // ignore
    }
  }

  // -----------------------
  // Upload tags multi-select actions
  // -----------------------
  @action
  openUploadTags() {
    this.uploadTagsOpen = true;
  }

  @action
  onUploadTagsQuery(e) {
    this.uploadTagsQuery = normalizeTagValue(e.target.value);
    this.uploadTagsOpen = true;
  }

  @action
  addUploadTag(tag) {
    const t = normalizeTagValue(tag);
    if (!t) return;

    this.uploadTagsSelected = uniqStrings([...(this.uploadTagsSelected || []), t]);
    this.uploadTagsQuery = "";
    this.uploadTagsOpen = true;
  }

  @action
  removeUploadTag(tag, ev) {
    ev?.stopPropagation?.();
    const t = String(tag || "").trim().toLowerCase();
    this.uploadTagsSelected = (this.uploadTagsSelected || []).filter((x) => String(x).toLowerCase() !== t);
  }

  @action
  onUploadTagsKeydown(e) {
    if (e.key === "Escape") {
      this.uploadTagsOpen = false;
      return;
    }

    if (e.key !== "Enter") return;
    e.preventDefault();

    const candidate = normalizeTagValue(this.uploadTagsQuery || "");
    if (!candidate) return;

    if (this.allowedTags.length) {
      const match = this.allowedTags.find((x) => String(x).toLowerCase() === candidate.toLowerCase());
      if (match) this.addUploadTag(match);
      return;
    }

    this.addUploadTag(candidate);
  }

  // -----------------------
  // Upload flow
  // -----------------------
  clearDuplicateUploadWarning() {
    this.duplicateUploadMessage = null;
    this.duplicateUploadDetails = null;
    this.pendingDuplicateUploadPayload = null;
  }

  clearUploadFeedback() {
    this.uploadFeedbackOpen = false;
    this.uploadFeedbackType = "error";
    this.uploadFeedbackTitle = "";
    this.uploadFeedbackMessage = "";
    this.clearDuplicateUploadWarning();
  }

  showUploadFeedback(message, { type = "error", title = null } = {}) {
    const fallback =
      type === "warning"
        ? "Please review the upload warning before continuing."
        : "Please check the selected file and try again.";
    const normalizedMessage = String(message || fallback).trim();

    this.uploadFeedbackType = type === "warning" ? "warning" : "error";
    this.uploadFeedbackTitle =
      title ||
      (this.uploadFeedbackType === "warning"
        ? "Upload warning"
        : "Upload could not be completed");
    this.uploadFeedbackMessage = normalizedMessage || fallback;
    this.uploadFeedbackOpen = true;
  }

  showUploadError(message, { title = "Upload could not be completed" } = {}) {
    this.clearDuplicateUploadWarning();
    this.showUploadFeedback(message, { type: "error", title });
  }

  buildUploadRegistrationPayload(uploadId, extra = {}) {
    const safeTitle = normalizePlainTextForSubmit(this.uploadTitle, {
      maxLength: MAX_TITLE_LENGTH,
      allowNewlines: false,
    });
    const safeDescription = normalizePlainTextForSubmit(this.uploadDescription, {
      maxLength: MAX_DESCRIPTION_LENGTH,
      allowNewlines: true,
    });

    const payload = {
      upload_id: uploadId,
      title: safeTitle,
      gender: this.uploadGender,
      authorized: !!this.uploadAuthorized,
      ...extra,
    };

    if (safeDescription) payload.description = safeDescription;

    const tags = uniqStrings((this.uploadTagsSelected || []).map((t) => normalizeTagValue(t)).filter(Boolean));
    if (tags.length) payload.tags = tags;

    // Watermark payload (video/images only, and only if enabled server-side)
    if (this.watermarkConfig?.enabled && this.isWatermarkableUploadSelected) {
      const watermarkEnabled = this.watermarkCanToggle ? !!this.uploadWatermarkEnabled : true;

      if (this.watermarkCanToggle) {
        payload.watermark_enabled = watermarkEnabled;
      }

      if (this.watermarkCanChoosePreset && watermarkEnabled) {
        const choice = String(this.uploadWatermarkPresetId || "").trim();
        if (choice) {
          // Newer plugin versions accept `watermark_choice`; older ones expect `watermark_preset_id`.
          payload.watermark_choice = choice;
          payload.watermark_preset_id = choice;
        }
      }
    }

    return payload;
  }

  async registerMediaUpload(payload) {
    return ajax("/media", { type: "POST", data: payload });
  }

  async completeSuccessfulUploadRegistration() {
    this.clearUploadFeedback();
    this.noticeMessage = I18n.t("media_gallery.uploading_notice");
    this.resetUploadForm();

    if (this.canViewMedia) {
      this.activeTab = "mine";
      this.page = 1;
      await this.refresh();

      this.schedulePollingIfNeeded();
    } else {
      this.showUpload = false;
      this.noticeMessage = `${I18n.t("media_gallery.uploading_notice")} You do not have permission to view the gallery, so the uploaded media will not be shown here.`;
    }
  }

  maybePrepareDuplicateUploadConfirmation(error, payload) {
    const response = error?.jqXHR?.responseJSON || {};
    const errorCode = String(response?.error_code || "").trim();
    if (!["duplicate_upload_warning", "duplicate_upload_blocked"].includes(errorCode)) {
      return false;
    }

    const duplicate = response?.duplicate || {};
    const overrideAllowed = duplicate?.override_allowed === true;
    this.duplicateUploadMessage = this.friendlyUploadErrorMessage(error);
    this.duplicateUploadDetails = duplicate;
    this.showUploadFeedback(this.duplicateUploadMessage, {
      type: overrideAllowed ? "warning" : "error",
      title: overrideAllowed ? "Possible duplicate file" : "Duplicate file blocked",
    });

    if (overrideAllowed) {
      this.pendingDuplicateUploadPayload = {
        ...payload,
        duplicate_override: true,
      };
    } else {
      this.pendingDuplicateUploadPayload = null;
    }

    return true;
  }

  @action
  dismissUploadFeedback() {
    if (this.uploadBusy) {
      return;
    }

    this.clearUploadFeedback();
  }

  @action
  cancelDuplicateUpload() {
    this.clearUploadFeedback();
  }

  @action
  async confirmDuplicateUpload() {
    if (!this.pendingDuplicateUploadPayload || this.uploadBusy) {
      return;
    }

    this.uploadBusy = true;
    this.errorMessage = null;
    this.noticeMessage = null;

    try {
      await this.registerMediaUpload(this.pendingDuplicateUploadPayload);
      await this.completeSuccessfulUploadRegistration();
    } catch (e) {
      this.showUploadError(this.friendlyUploadErrorMessage(e));
    } finally {
      this.uploadBusy = false;
    }
  }

  async refreshUploadPolicyForSubmit() {
    try {
      const res = await ajax("/media/config");
      this.uploadPolicy = res?.upload_policy || null;
      this.permissions = normalizePermissionsPayload(res?.permissions);
      this.mediaConfigLoaded = true;
      return true;
    } catch (e) {
      const status = Number(e?.jqXHR?.status || 0);

      if (status === 403 || status === 404) {
        this.uploadPolicy = null;
        this.permissions = {
          can_view: false,
          can_upload: false,
          access_blocked: false,
          viewer_groups: [],
          uploader_groups: [],
        };
        this.mediaConfigLoaded = true;
        return false;
      }

      // Keep the last successfully loaded policy if this best-effort refresh fails.
      // The actual upload request will still return a concrete error if the cached
      // settings are stale.
      return false;
    }
  }

  get chunkedUploadPolicy() {
    return this.uploadPolicy?.chunked_uploads || { enabled: false };
  }

  shouldUseChunkedUpload(file = this.uploadFile) {
    if (!file) return false;

    const policy = this.chunkedUploadPolicy;
    if (!policy?.enabled) return false;

    const thresholdBytes = normalizePositiveInteger(
      policy.threshold_bytes,
      normalizePositiveInteger(policy.threshold_mb, 80) * BYTES_PER_MB
    );
    const chunkSizeBytes = normalizePositiveInteger(
      policy.chunk_size_bytes,
      normalizePositiveInteger(policy.chunk_size_mb, 25) * BYTES_PER_MB
    );

    return thresholdBytes > 0 && chunkSizeBytes > 0 && Number(file.size || 0) >= thresholdBytes;
  }

  resetUploadProgress() {
    this.uploadProgressPercent = 0;
    this.uploadProgressText = "";
    this.chunkedUploadSessionId = null;
    this.chunkedUploadCancelling = false;
    this._chunkedUploadCancelled = false;
    this._chunkedUploadCompleted = false;
  }

  updateUploadProgress(percent, text) {
    this.uploadProgressPercent = Math.max(0, Math.min(100, Number(percent || 0)));
    this.uploadProgressText = String(text || "").trim();
  }

  async uploadFileViaDiscourseUpload(file) {
    const fd = new FormData();
    fd.append("upload_type", "composer");
    fd.append("synchronous", "true");
    fd.append("file", file);

    return ajax("/uploads.json", {
      type: "POST",
      data: fd,
      processData: false,
      contentType: false,
    });
  }

  async uploadFileViaChunkedEndpoint(file) {
    this.resetUploadProgress();
    this.updateUploadProgress(1, "Preparing large file upload…");

    const startRes = await ajax("/media/chunked/start", {
      type: "POST",
      data: {
        filename: file.name,
        filesize: file.size,
        content_type: file.type || "",
      },
    });

    const sessionId = String(startRes?.session_id || "").trim();
    const chunkSizeBytes = normalizePositiveInteger(startRes?.chunk_size_bytes);
    const totalParts = normalizePositiveInteger(startRes?.total_parts);

    if (!sessionId || chunkSizeBytes <= 0 || totalParts <= 0) {
      throw new Error("Large upload could not be started. Please try again.");
    }

    this.chunkedUploadSessionId = sessionId;

    for (let partNumber = 1; partNumber <= totalParts; partNumber++) {
      if (this._chunkedUploadCancelled) {
        throw createUploadCancelledError();
      }

      const start = (partNumber - 1) * chunkSizeBytes;
      const end = Math.min(start + chunkSizeBytes, file.size);
      const chunk = file.slice(start, end);
      const progressPrefix = totalParts > 1 ? `Uploading chunk ${partNumber} of ${totalParts}` : "Uploading file";
      this.updateUploadProgress(Math.round(((partNumber - 1) / totalParts) * 92) + 2, `${progressPrefix}…`);

      const fd = new FormData();
      fd.append("session_id", sessionId);
      fd.append("part_number", String(partNumber));
      fd.append("chunk", chunk, `${file.name}.part-${partNumber}`);

      await this.uploadChunkWithRetry(sessionId, fd, partNumber);

      this.updateUploadProgress(Math.round((partNumber / totalParts) * 92) + 2, `${progressPrefix} complete…`);
    }

    if (this._chunkedUploadCancelled) {
      throw createUploadCancelledError();
    }

    this.updateUploadProgress(96, "Finalizing upload…");
    const completeRes = await ajax("/media/chunked/complete", {
      type: "POST",
      data: { session_id: sessionId },
    });

    this._chunkedUploadCompleted = true;
    this.chunkedUploadSessionId = null;
    this.updateUploadProgress(98, "Registering media item…");

    return completeRes;
  }

  async fetchChunkedUploadStatus(sessionId) {
    const sid = String(sessionId || "").trim();
    if (!sid) return null;

    try {
      return await ajax("/media/chunked/status", {
        type: "GET",
        data: { session_id: sid },
      });
    } catch {
      return null;
    }
  }

  async chunkAlreadyUploaded(sessionId, partNumber) {
    const status = await this.fetchChunkedUploadStatus(sessionId);
    const uploadedParts = Array.isArray(status?.uploaded_parts) ? status.uploaded_parts : [];
    return uploadedParts.map((value) => Number(value)).includes(Number(partNumber));
  }

  async uploadChunkWithRetry(sessionId, formData, partNumber) {
    const maxAttempts = 3;
    let lastError = null;

    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
      if (this._chunkedUploadCancelled) {
        throw createUploadCancelledError();
      }

      try {
        return await ajax("/media/chunked/part", {
          type: "POST",
          data: formData,
          processData: false,
          contentType: false,
        });
      } catch (e) {
        lastError = e;

        if (shouldRetryChunkUpload(e)) {
          this.updateUploadProgress(this.uploadProgressPercent, `Checking chunk ${partNumber} upload status…`);
          if (await this.chunkAlreadyUploaded(sessionId, partNumber)) {
            return { ok: true, recovered: true, part_number: partNumber };
          }
        }

        if (attempt >= maxAttempts || !shouldRetryChunkUpload(e)) {
          throw e;
        }

        this.updateUploadProgress(
          this.uploadProgressPercent,
          `Chunk ${partNumber} failed temporarily; retrying (${attempt + 1}/${maxAttempts})…`
        );
        await delay(750 * attempt);
      }
    }

    throw lastError || new Error("Upload chunk failed.");
  }

  async abortChunkedUploadSession(sessionId) {
    const sid = String(sessionId || "").trim();
    if (!sid) return;

    try {
      await ajax("/media/chunked/abort", {
        type: "POST",
        data: { session_id: sid },
      });
    } catch {
      // Best-effort cleanup. The scheduled cleanup job will remove expired chunks.
    }
  }

  @action
  async cancelChunkedUpload() {
    if (!this.canCancelChunkedUpload) return;

    const sessionId = this.chunkedUploadSessionId;
    this._chunkedUploadCancelled = true;
    this.chunkedUploadCancelling = true;
    this.updateUploadProgress(this.uploadProgressPercent, "Cancelling upload…");
    await this.abortChunkedUploadSession(sessionId);
  }

  @action
  async submitUpload() {
    this.noticeMessage = null;
    this.errorMessage = null;
    this.clearUploadFeedback();
    this.resetUploadProgress();

    await this.refreshUploadPolicyForSubmit();

    if (!this.canUploadMedia) {
      this.errorMessage = this.uploadAccessMessage;
      return;
    }

    if (!this.uploadFile) {
      this.showUploadError(I18n.t("media_gallery.errors.missing_file"));
      return;
    }

    if (!this.uploadTitle?.trim()) {
      this.showUploadError(I18n.t("media_gallery.errors.missing_title"));
      return;
    }

    if (!this.uploadGender) {
      this.showUploadError(I18n.t("media_gallery.errors.missing_gender"));
      return;
    }

    if (!this.uploadAuthorized) {
      this.showUploadError(
        this.uploadTermsUrl
          ? I18n.t("media_gallery.errors.missing_authorization_with_terms")
          : I18n.t("media_gallery.errors.missing_authorization")
      );
      return;
    }

    const preflightError = await this.validateUploadFileBeforeSend();
    if (preflightError) {
      this.showUploadError(preflightError);
      return;
    }

    this.uploadBusy = true;
    let sessionToAbort = null;

    try {
      const uploadRes = this.shouldUseChunkedUpload(this.uploadFile)
        ? await this.uploadFileViaChunkedEndpoint(this.uploadFile)
        : await this.uploadFileViaDiscourseUpload(this.uploadFile);

      sessionToAbort = this.chunkedUploadSessionId;

      const uploadId = uploadRes?.upload_id || uploadRes?.id;
      if (!uploadId) {
        throw new Error(I18n.t("media_gallery.errors.upload_failed"));
      }

      const payload = this.buildUploadRegistrationPayload(uploadId);

      try {
        if (this.shouldUseChunkedUpload(this.uploadFile)) {
          this.updateUploadProgress(99, "Creating media item…");
        }
        await this.registerMediaUpload(payload);
      } catch (registrationError) {
        if (this.maybePrepareDuplicateUploadConfirmation(registrationError, payload)) {
          return;
        }

        throw registrationError;
      }

      this.updateUploadProgress(100, "Upload complete.");
      await this.completeSuccessfulUploadRegistration();
    } catch (e) {
      if (e?.hbUploadCancelled) {
        this.noticeMessage = "Upload cancelled.";
      } else {
        this.showUploadError(this.friendlyUploadErrorMessage(e));
      }
    } finally {
      const pendingSession = sessionToAbort || this.chunkedUploadSessionId;
      if (pendingSession && !this._chunkedUploadCompleted) {
        await this.abortChunkedUploadSession(pendingSession);
      }

      this.uploadBusy = false;
      this.chunkedUploadCancelling = false;
      this.chunkedUploadSessionId = null;
      this._chunkedUploadCancelled = false;
      this._chunkedUploadCompleted = false;
      if (!this.uploadFeedbackOpen) {
        this.uploadProgressText = "";
        this.uploadProgressPercent = 0;
      }
    }
  }

  // -----------------------
  // Edit flow (My uploads only)
  // -----------------------
  _resetEditForm() {
    this.editOpen = false;
    this.editItem = null;
    this.editBusy = false;
    this.editTitle = "";
    this.editDescription = "";
    this.editGender = "";
    this.editTagsSelected = [];
    this.editTagsQuery = "";
    this.editTagsOpen = false;
  }

  @action setEditTitle(e) { this.editTitle = normalizePlainTextForTyping(e.target.value, { maxLength: MAX_TITLE_LENGTH, allowNewlines: false }); }
  @action setEditDescription(e) { this.editDescription = normalizePlainTextForTyping(e.target.value, { maxLength: MAX_DESCRIPTION_LENGTH, allowNewlines: true }); }
  @action setEditGender(e) { this.editGender = e.target.value; }

  @action
  openEditTags() {
    this.editTagsOpen = true;
  }

  @action
  onEditTagsQuery(e) {
    this.editTagsQuery = normalizeTagValue(e.target.value);
    this.editTagsOpen = true;
  }

  @action
  addEditTag(tag) {
    const t = normalizeTagValue(tag);
    if (!t) return;

    this.editTagsSelected = uniqStrings([...(this.editTagsSelected || []), t]);
    this.editTagsQuery = "";
    this.editTagsOpen = true;
  }

  @action
  removeEditTag(tag, ev) {
    ev?.stopPropagation?.();
    const t = String(tag || "").trim().toLowerCase();
    this.editTagsSelected = (this.editTagsSelected || []).filter((x) => String(x).toLowerCase() !== t);
  }

  @action
  onEditTagsKeydown(e) {
    if (e.key === "Escape") {
      this.editTagsOpen = false;
      return;
    }

    if (e.key !== "Enter") return;
    e.preventDefault();

    const candidate = normalizeTagValue(this.editTagsQuery || "");
    if (!candidate) return;

    if (this.allowedTags.length) {
      const match = this.allowedTags.find((x) => String(x).toLowerCase() === candidate.toLowerCase());
      if (match) {
        this.addEditTag(match);
      }
      return;
    }

    this.addEditTag(candidate);
  }

  @action
  openEditModal(item, ev) {
    ev?.stopPropagation?.();
    if (!this.isMine) return;
    if (!item?.public_id) return;

    this.errorMessage = null;
    this.noticeMessage = null;

    this.editOpen = true;
    this.editItem = item;
    this.editBusy = false;
    this.editTitle = normalizePlainTextForSubmit(item.title || "", { maxLength: MAX_TITLE_LENGTH, allowNewlines: false });
    this.editDescription = normalizePlainTextForSubmit(item.description || "", { maxLength: MAX_DESCRIPTION_LENGTH, allowNewlines: true });
    this.editGender = normalizeGenderValue(item.gender || item.file_contains || item.fileContains || item.contains || "");
    this.editTagsSelected = uniqStrings((item.tags || []).map((t) => normalizeTagValue(t)).filter(Boolean));
    this.editTagsQuery = "";
    this.editTagsOpen = false;
  }

  @action
  closeEditModal() {
    if (this.editBusy) return;
    this._resetEditForm();
  }

  @action
  handleEditModalClick(e) {
    const target = e?.target;
    if (!target?.closest?.('[data-hb-ms="edit"]')) {
      this.editTagsOpen = false;
    }
    e?.stopPropagation?.();
  }

  @action
  async confirmEdit() {
    const publicId = this.editItem?.public_id;
    if (!publicId) return;

    if (!this.editTitle?.trim()) {
      this.errorMessage = I18n.t("media_gallery.errors.missing_title");
      return;
    }

    if (!this.editGender) {
      this.errorMessage = I18n.t("media_gallery.errors.missing_gender");
      return;
    }

    this.editBusy = true;
    this.errorMessage = null;
    this.noticeMessage = null;

    const payload = {
      title: normalizePlainTextForSubmit(this.editTitle, {
        maxLength: MAX_TITLE_LENGTH,
        allowNewlines: false,
      }),
      description:
        normalizePlainTextForSubmit(this.editDescription, {
          maxLength: MAX_DESCRIPTION_LENGTH,
          allowNewlines: true,
        }) || "",
      gender: this.editGender,
      tags: uniqStrings((this.editTagsSelected || []).map((t) => normalizeTagValue(t)).filter(Boolean)),
    };

    try {
      const res = await ajax(`/media/${publicId}`, { type: "PUT", data: payload });
      const responseItem = res?.media_item || { ...this.editItem, ...payload };
      const updated = {
        ...responseItem,
        _hb_media_type: this._normalizeMediaType(
          responseItem.media_type || responseItem.type || responseItem.mediaType
        ),
      };

      this._updateItemByPublicId(publicId, updated);
      this.noticeMessage = I18n.t("media_gallery.updated_notice");
      this._resetEditForm();
      await this.refresh({ silent: true });
    } catch (e) {
      this.editBusy = false;
      this.errorMessage =
        e?.jqXHR?.responseJSON?.errors?.join(", ") ||
        e?.message ||
        I18n.t("media_gallery.errors.update_failed");
    }
  }

  // -----------------------
  // Delete flow (My uploads only)
  // -----------------------
  @action
  openDeleteConfirm(item, ev) {
    ev?.stopPropagation?.();
    if (!this.isMine) return;
    if (!item?.public_id) return;

    if (isProcessingStatus(item.status)) {
      this.noticeMessage = I18n.t("media_gallery.processing_delete_notice");
      return;
    }

    this.errorMessage = null;
    this.noticeMessage = null;

    this.deleteOpen = true;
    this.deleteItem = item;
    this.deleteBusy = false;
  }

  @action
  closeDeleteConfirm() {
    if (this.deleteBusy) return;
    this.deleteOpen = false;
    this.deleteItem = null;
    this.deleteBusy = false;
  }

  @action
  async confirmDelete() {
    if (!this.deleteItem?.public_id) return;

    this.deleteBusy = true;
    this.errorMessage = null;
    this.noticeMessage = null;

    try {
      await ajax(`/media/${this.deleteItem.public_id}`, { type: "DELETE" });

      if (this.previewOpen && this.previewItem?.public_id === this.deleteItem.public_id) {
        this.closePreview();
      }

      this.noticeMessage = I18n.t("media_gallery.deleted_notice");
      this.deleteOpen = false;
      this.deleteItem = null;
      this.deleteBusy = false;

      await this.refresh();

      if ((this.items?.length || 0) === 0 && this.page > 1) {
        this.page = this.page - 1;
        await this.refresh();
      }
    } catch (e) {
      this.deleteBusy = false;
      this.errorMessage = e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Delete failed.";
    }
  }

  // -----------------------
  // Thumbnails
  //
  // "Outside the box" fix:
  // The previous implementation preloaded thumbnails with `new Image()` and
  // then tried to mirror that state into the template. In practice (especially
  // with list refreshes / polling) the UI state can get out of sync: the network
  // shows thumbnails downloaded, but the UI keeps showing the placeholder.
  //
  // To make this rock-solid:
  // - Render <img> directly from `thumbnail_url` (browser handles caching).
  // - Use native `loading="lazy"` to avoid request floods.
  // - On errors (incl. 429), retry with exponential backoff a few times.
  // - After retry limit, fall back to the placeholder (no broken-image icon).
  //
  // Retry/failure state is stored by `public_id` so it survives refresh().
  // -----------------------
  _applyThumbFailureState(items) {
    for (const it of items || []) {
      const id = it?.public_id;
      it._thumbFailed = !!(id && this._thumbFailures.has(id));
    }
  }

  @action
  onThumbLoad(item) {
    const id = item?.public_id;
    if (!id) return;

    this._thumbRetryById.delete(id);
    if (this._thumbFailures.has(id)) {
      this._thumbFailures.delete(id);
      const current = (this.items || []).find((x) => x?.public_id === id);
      if (current && current._thumbFailed) {
        current._thumbFailed = false;
        this.items = [...this.items];
      }
    }
  }

  // Called by <img onerror>
  @action
  onThumbError(item, ev) {
    const id = item?.public_id;
    const base = ev?.target?.dataset?.thumbBase || item?.thumbnail_url;
    if (!id || !base) return;

    const prev = this._thumbRetryById.get(id) || 0;
    const attempt = prev + 1;
    this._thumbRetryById.set(id, attempt);

    // Hide the broken-image icon immediately
    try {
      if (ev?.target) ev.target.src = TRANSPARENT_GIF;
    } catch {
      // ignore
    }

    if (attempt <= THUMB_RETRY_LIMIT) {
      const delay = THUMB_RETRY_BASE_DELAY_MS * Math.pow(2, attempt - 1);
      setTimeout(() => {
        if (this._destroyed) return;

        // Try again on the *same* DOM element (if it still exists)
        try {
          if (!ev?.target) return;
          const sep = base.includes("?") ? "&" : "?";
          ev.target.src = `${base}${sep}retry=${Date.now()}`;
        } catch {
          // ignore
        }
      }, delay);
      return;
    }

    // Give up: mark failed for this id so refresh() keeps showing placeholder
    this._thumbFailures.add(id);
    this._thumbRetryById.delete(id);
    const current = (this.items || []).find((x) => x?.public_id === id);
    if (current) {
      current._thumbFailed = true;
      this.items = [...this.items];
    }
  }

  // -----------------------
  // Comments flow
  // -----------------------
  _resetPreviewComments() {
    this.previewTab = "details";
    this.comments = [];
    this.commentsLoaded = false;
    this.commentsLoading = false;
    this.commentsHasMoreBefore = false;
    this.commentsBeforeId = null;
    this.commentsError = "";
    this.commentBody = "";
    this.commentSubmitting = false;
    this.editingCommentId = null;
    this.editingCommentBody = "";
    this.editingCommentSubmitting = false;
    this.highlightedCommentId = null;
  }

  async _openPendingMediaDeepLink() {
    const publicId = this._pendingOpenPublicId;
    if (!publicId) return;

    const commentId = this._pendingOpenCommentId;
    const key = this._deepLinkKey(publicId, commentId);

    // Consume the pending values before awaiting, so a failed lookup does not
    // loop forever. Route changes can set them again with a new key.
    this._pendingOpenPublicId = null;
    this._pendingOpenCommentId = null;

    if (this._deepLinkOpenPromise) {
      try {
        await this._deepLinkOpenPromise;
      } catch {
        // ignore previous attempt and continue with the latest deep link
      }
    }

    const run = async () => {
      if (this.previewOpen && this.previewItem?.public_id === publicId) {
        if (commentId) {
          this.previewTab = "comments";
          await this.loadComments({ reset: true, highlightId: commentId });
        }
        this._lastHandledDeepLinkKey = key;
        return;
      }

      if (this.previewOpen) {
        this.closePreview();
      }

      let item = (this.items || []).find((entry) => entry?.public_id === publicId);

      if (!item) {
        try {
          item = await ajax(`/media/${publicId}`, { type: "GET" });
          item = this._decorateItem(item);
        } catch (e) {
          this.noticeMessage = null;
          this.errorMessage =
            e?.jqXHR?.responseJSON?.message ||
            e?.jqXHR?.responseJSON?.error ||
            e?.message ||
            I18n.t("media_gallery.errors.not_available");
          return;
        }
      }

      if (item?.public_id) {
        await this.openPreview(item, { commentId });
        this._lastHandledDeepLinkKey = key;
      }
    };

    this._deepLinkOpenPromise = run();
    try {
      await this._deepLinkOpenPromise;
    } finally {
      if (this._deepLinkOpenPromise) {
        this._deepLinkOpenPromise = null;
      }
    }
  }

  get commentsEnabled() {
    return !!(this.canViewMedia && this.commentsConfig?.enabled && this.previewItem?.public_id);
  }

  get canComment() {
    return !!(this.commentsEnabled && this.commentsConfig?.can_comment);
  }

  get commentLikesEnabled() {
    return !!(this.commentsEnabled && this.commentsConfig?.likes_enabled);
  }

  get canLikeComments() {
    return !!(this.commentLikesEnabled && this.commentsConfig?.can_like);
  }

  get commentReportsEnabled() {
    return !!(this.commentsEnabled && this.commentsConfig?.reports_enabled);
  }

  get canReportComments() {
    return !!(this.commentReportsEnabled && this.commentsConfig?.can_report);
  }

  get commentMaxLength() {
    return parseBoundedInteger(this.commentsConfig?.max_length, {
      defaultValue: DEFAULT_COMMENT_MAX_LENGTH,
      min: 50,
      max: 5000,
    });
  }

  get commentSubmitDisabled() {
    if (!this.canComment) return true;
    if (this.commentSubmitting) return true;
    return !normalizePlainTextForSubmit(this.commentBody, { maxLength: this.commentMaxLength, allowNewlines: true });
  }

  commentAuthor(comment) {
    return mediaCommentAuthor(comment);
  }

  commentAuthorUsername(comment) {
    return mediaCommentAuthorUsername(comment);
  }

  commentProfileUrl(comment) {
    return mediaCommentProfileUrl(comment);
  }

  commentAvatarUrl(comment) {
    return mediaCommentAvatarUrl(comment);
  }

  commentPermalinkUrl(comment) {
    return mediaCommentPermalinkUrl(comment);
  }

  commentLiked(comment) {
    return comment?.liked === true || comment?.liked_by_current_user === true;
  }

  commentLikesCount(comment) {
    const count = parseInt(comment?.likes_count || 0, 10);
    return Number.isFinite(count) ? Math.max(0, count) : 0;
  }

  commentReported = (comment) => {
    return comment?.reported_by_current_user === true || comment?._reportedByMe === true;
  };

  isOwnComment = (comment) => {
    if (!comment) return false;
    if (comment.mine === true) return true;

    const currentUserId = Number(this.currentUser?.id);
    const commentUserId = Number(comment?.user_id || comment?.user?.id);
    if (Number.isFinite(currentUserId) && Number.isFinite(commentUserId) && currentUserId === commentUserId) {
      return true;
    }

    const currentUsername = String(this.currentUser?.username || "").trim().toLowerCase();
    const commentUsername = String(mediaCommentAuthorUsername(comment) || "").trim().toLowerCase();
    return !!(currentUsername && commentUsername && currentUsername === commentUsername);
  };

  canReportComment = (comment) => {
    if (!comment || this.commentReported(comment) || this.isOwnComment(comment)) {
      return false;
    }

    // Prefer the global config, but keep this tolerant for cached/older comment
    // payloads while the component and plugin are updated independently. The
    // server remains the authority and will still reject forbidden reports.
    if (this.canReportComments) {
      return comment.can_report !== false;
    }

    return comment.can_report === true;
  };

  canEditComment = (comment) => {
    if (!comment || this.editingCommentSubmitting) return false;
    if (comment.can_edit === false) return false;
    if (comment.can_edit === true) return true;

    // Tolerate older cached comment payloads, but keep the action limited to
    // own comments. The server remains authoritative for the exact edit window
    // and open-report checks.
    return !!(this.commentsConfig?.can_edit && this.isOwnComment(comment) && !this.commentReported(comment));
  };

  canDeleteComment = (comment) => {
    if (!comment) return false;

    // The server is the final authority and already allows staff/admin to
    // remove any comment while regular users can only remove their own. Keep
    // the frontend aligned with that policy, but tolerate older cached comment
    // payloads where can_delete may be missing.
    if (comment.can_delete === true) return true;
    if (this.isOwnComment(comment)) return true;

    return !!(this.currentUser?.staff || this.currentUser?.admin);
  };

  isEditingComment = (comment) => {
    return !!(comment?.id && Number(comment.id) === Number(this.editingCommentId));
  };

  commentEdited = (comment) => {
    return comment?.edited === true || Number(comment?.edit_count || 0) > 0 || !!comment?.last_edited_at;
  };

  get commentEditSaveDisabled() {
    if (this.editingCommentSubmitting) return true;
    return !normalizePlainTextForSubmit(this.editingCommentBody, { maxLength: this.commentMaxLength, allowNewlines: true });
  }

  _triggerNativeUserCard(username, event) {
    if (!event) return;

    // Keep normal profile-link behavior for modified clicks / new-tab actions.
    if (event.button && event.button !== 0) return;
    if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;

    const cleanedUsername = this.cleanUsername(username);
    if (!cleanedUsername || cleanedUsername === "unknown") return;

    const target = event.currentTarget || event.target?.closest?.("[data-user-card]");
    if (!target || !this.appEvents?.trigger) return;

    // The media preview is a custom overlay, so Discourse's delegated
    // card-click listener is not always attached to the custom DOM. Trigger
    // the native user-card entry point directly, while keeping modified clicks
    // as normal profile-link navigation.
    event.preventDefault?.();
    event.stopPropagation?.();
    this._raiseNativeCardLayer();
    this.appEvents.trigger("topic-header:trigger-user-card", cleanedUsername, target, event);
    this._raiseNativeCardLayer();
  }

  @action
  handleCommentAuthorClick(comment, event) {
    if (!comment) return;
    this._triggerNativeUserCard(this.commentAuthorUsername(comment), event);
  }

  @action
  handleUploaderUserClick(username, event) {
    this._triggerNativeUserCard(username, event);
  }

  likeUserUsername(user) {
    return this.cleanUsername(String(user?.username || user?.displayUsername || "unknown"));
  }

  likeUserAvatarUrlFromTemplate(template, size = 45) {
    if (!template) return null;

    const url = String(template).replace("{size}", String(size));
    if (url.startsWith("//")) {
      const protocol = typeof window !== "undefined" ? window.location.protocol : "https:";
      return `${protocol}${url}`;
    }
    return url;
  }

  normalizeLikeUserPayload(user) {
    if (!user || typeof user !== "object") return null;

    const username = this.cleanUsername(String(user.username || user.display_username || user.displayUsername || ""));
    if (!username) return null;

    const name = normalizeNoticeText(user.name || user.display_name || user.displayName, { maxLength: 120 });
    const directProfileUrl = normalizeSafeLinkUrl(user.profile_url || user.profileUrl);

    return {
      id: user.id,
      username,
      displayUsername: username,
      secondaryName: name && name.toLowerCase() !== username.toLowerCase() ? name : "",
      profileUrl: directProfileUrl || `/u/${username}`,
      avatarUrl: this.likeUserAvatarUrlFromTemplate(user.avatar_template || user.avatarTemplate),
      likedAt: user.liked_at || user.likedAt || null,
    };
  }

  normalizeLikeUsersResponse(res) {
    const candidates = Array.isArray(res?.users)
      ? res.users
      : Array.isArray(res?.likers)
        ? res.likers
        : Array.isArray(res?.likes)
          ? res.likes
          : [];

    return candidates.map((user) => this.normalizeLikeUserPayload(user)).filter(Boolean);
  }

  optimisticCurrentLikeUser(item) {
    if (!item?.liked || !this.currentUser?.username) return null;

    return this.normalizeLikeUserPayload({
      id: this.currentUser.id,
      username: this.currentUser.username,
      name: this.currentUser.name,
      avatar_template: this.currentUser.avatar_template,
      profile_url: `/u/${this.cleanUsername(String(this.currentUser.username))}`,
    });
  }

  likeDetailsErrorMessage(error) {
    const response = error?.jqXHR?.responseJSON;
    const errors = response?.errors;

    if (Array.isArray(errors) && errors.length) {
      return errors.filter(Boolean).join(", ");
    }

    return (
      response?.message ||
      response?.error ||
      (typeof errors === "string" ? errors : "") ||
      error?.message ||
      I18n.t("media_gallery.like_details_error")
    );
  }

  @action
  handleLikeUserClick(user, event) {
    this._triggerNativeUserCard(this.likeUserUsername(user), event);
  }

  _normalizePreviewComment(comment, publicId) {
    if (!comment || typeof comment !== "object") return comment;

    const liked = comment.liked === true || comment.liked_by_current_user === true;
    const likesCount = parseInt(comment.likes_count || 0, 10) || 0;

    const withContext = {
      ...comment,
      liked,
      liked_by_current_user: liked,
      likes_count: Math.max(0, likesCount),
      can_like: comment.can_like === true,
      can_report: comment.can_report === false ? false : comment.can_report === true,
      can_edit: comment.can_edit === false ? false : comment.can_edit === true,
      edited: comment.edited === true || comment.edit_count > 0 || !!comment.last_edited_at,
      last_edited_at: comment.last_edited_at || null,
      edit_count: parseInt(comment.edit_count || 0, 10) || 0,
      reported_by_current_user: comment.reported_by_current_user === true || comment._reportedByMe === true,
      _reportedByMe: comment.reported_by_current_user === true || comment._reportedByMe === true,
      _media_public_id: publicId,
      _deep_link_path: this.commentsConfig?.deep_link_path,
    };

    if (!withContext.comment_url) {
      withContext.comment_url = mediaCommentPermalinkUrl(withContext);
    }

    return withContext;
  }

  _normalizePreviewComments(comments, publicId) {
    return (comments || []).map((comment) => this._normalizePreviewComment(comment, publicId));
  }

  formatCommentCreatedAt(iso) {
    return formatDateShort(iso);
  }

  _mergeComments(existing, incoming) {
    const byId = new Map();
    for (const entry of [...(existing || []), ...(incoming || [])]) {
      if (!entry?.id) continue;
      byId.set(Number(entry.id), entry);
    }
    return [...byId.values()].sort((a, b) => Number(a.id) - Number(b.id));
  }

  _updateCommentById(commentId, updates) {
    if (!commentId || !Array.isArray(this.comments)) return;

    const id = Number(commentId);
    let changed = false;
    const nextComments = this.comments.map((entry) => {
      if (Number(entry?.id) !== id) return entry;
      changed = true;
      return { ...entry, ...updates };
    });

    if (changed) {
      this.comments = nextComments;
    }
  }

  _syncCommentsCount(publicId, count, lastCommentedAt = undefined) {
    if (!publicId || count == null) return;

    const updates = { comments_count: Math.max(0, parseInt(count, 10) || 0) };
    if (lastCommentedAt !== undefined) {
      updates.last_commented_at = lastCommentedAt;
    }
    this._updateItemByPublicId(publicId, updates);

    if (this.previewItem?.public_id === publicId) {
      this.previewItem = { ...this.previewItem, ...updates };
    }
  }

  async loadComments({ reset = false, beforeId = null, highlightId = null } = {}) {
    const publicId = this.previewItem?.public_id;
    if (!publicId || !this.commentsEnabled) return;
    if (this.commentsLoading) return;

    this.commentsLoading = true;
    this.commentsError = "";

    try {
      const data = {};
      const cursor = beforeId ? Number(beforeId) : null;
      if (highlightId && reset) {
        data.comment_id = Number(highlightId);
      } else if (cursor) {
        data.before_id = cursor;
      }

      const res = await ajax(`/media/${publicId}/comments`, { type: "GET", data });
      const incoming = this._normalizePreviewComments(
        Array.isArray(res?.comments) ? res.comments : [],
        publicId
      );

      this.comments = reset ? incoming : this._mergeComments(incoming, this.comments);
      this.commentsLoaded = true;
      this.commentsHasMoreBefore = res?.has_more_before === true;
      this.commentsBeforeId = res?.next_before_id || null;
      this._syncCommentsCount(publicId, res?.comments_count ?? res?.total);

      if (highlightId) {
        if (res?.comment_found === false) {
          this.highlightedCommentId = null;
          this.commentsError = I18n.t("media_gallery.comment_deeplink_not_found");
        } else {
          this.highlightedCommentId = Number(res?.focused_comment_id || highlightId);
          setTimeout(() => {
            try {
              document.querySelector(`[data-hb-comment-id="${Number(this.highlightedCommentId)}"]`)?.scrollIntoView?.({ block: "center", behavior: "smooth" });
            } catch {
              // ignore
            }
          }, 100);
        }
      }
    } catch (e) {
      this.commentsError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t("media_gallery.comment_load_failed");
    } finally {
      this.commentsLoading = false;
      this._schedulePreviewMeasure();
    }
  }

  @action
  setPreviewTab(tab) {
    const next = tab === "comments" ? "comments" : "details";
    this.previewTab = next;
    if (next === "comments") {
      const expectedCount = Math.max(0, parseInt(this.previewItem?.comments_count || 0, 10) || 0);
      if (!this.commentsLoaded || expectedCount > (this.comments || []).length) {
        this.loadComments({ reset: true });
      }
    }
    this._schedulePreviewMeasure();
  }

  @action
  loadEarlierComments() {
    if (!this.commentsHasMoreBefore || this.commentsLoading) return;
    this.loadComments({ reset: false, beforeId: this.commentsBeforeId });
  }

  @action
  setCommentBody(e) {
    this.commentBody = normalizePlainTextForTyping(e?.target?.value, {
      maxLength: this.commentMaxLength,
      allowNewlines: true,
    });
  }

  @action
  async submitComment() {
    if (this.commentSubmitDisabled) return;

    const publicId = this.previewItem?.public_id;
    if (!publicId) return;

    const body = normalizePlainTextForSubmit(this.commentBody, {
      maxLength: this.commentMaxLength,
      allowNewlines: true,
    });
    if (!body) return;

    this.commentSubmitting = true;
    this.commentsError = "";
    this.errorMessage = null;

    try {
      const res = await ajax(`/media/${publicId}/comments`, { type: "POST", data: { body } });
      if (res?.comment) {
        const comment = this._normalizePreviewComment(res.comment, publicId);
        this.comments = this._mergeComments(this.comments, [comment]);
        this.commentsLoaded = true;
        this.highlightedCommentId = Number(comment.id);
      }
      this.commentBody = "";
      this._syncCommentsCount(publicId, res?.comments_count, res?.last_commented_at);
    } catch (e) {
      this.commentsError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t("media_gallery.comment_failed");
    } finally {
      this.commentSubmitting = false;
    }
  }

  @action
  startEditComment(comment, ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();
    if (!this.canEditComment(comment)) return;

    this.editingCommentId = Number(comment.id);
    this.editingCommentBody = normalizePlainTextForTyping(comment.body || "", {
      maxLength: this.commentMaxLength,
      allowNewlines: true,
    });
    this.commentsError = "";
  }

  @action
  cancelEditComment(ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();
    if (this.editingCommentSubmitting) return;

    this.editingCommentId = null;
    this.editingCommentBody = "";
  }

  @action
  setEditingCommentBody(e) {
    this.editingCommentBody = normalizePlainTextForTyping(e?.target?.value, {
      maxLength: this.commentMaxLength,
      allowNewlines: true,
    });
  }

  @action
  async saveEditedComment(comment, ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();

    const publicId = this.previewItem?.public_id;
    const commentId = comment?.id;
    if (!publicId || !commentId || !this.isEditingComment(comment) || this.commentEditSaveDisabled) return;

    const body = normalizePlainTextForSubmit(this.editingCommentBody, {
      maxLength: this.commentMaxLength,
      allowNewlines: true,
    });
    if (!body) return;

    this.editingCommentSubmitting = true;
    this.commentsError = "";

    try {
      const res = await ajax(`/media/${publicId}/comments/${commentId}`, { type: "PATCH", data: { body } });
      if (res?.comment) {
        const updated = this._normalizePreviewComment(res.comment, publicId);
        this._updateCommentById(commentId, updated);
      } else {
        this._updateCommentById(commentId, {
          body,
          edited: true,
          edit_count: Number(comment?.edit_count || 0) + 1,
          last_edited_at: new Date().toISOString(),
        });
      }
      this.editingCommentId = null;
      this.editingCommentBody = "";
    } catch (e) {
      this.commentsError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t("media_gallery.comment_edit_failed");
    } finally {
      this.editingCommentSubmitting = false;
    }
  }

  @action
  async toggleCommentLike(comment, ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();

    const publicId = this.previewItem?.public_id;
    const commentId = comment?.id;
    if (!publicId || !commentId || !this.commentLikesEnabled) return;
    if (!comment?.can_like || comment?._likePending) return;

    const wasLiked = this.commentLiked(comment);
    const wasCount = this.commentLikesCount(comment);
    const nextLiked = !wasLiked;
    const nextCount = Math.max(0, wasLiked ? wasCount - 1 : wasCount + 1);
    const endpoint = wasLiked
      ? `/media/${publicId}/comments/${commentId}/unlike`
      : `/media/${publicId}/comments/${commentId}/like`;

    this.commentsError = "";
    this._updateCommentById(commentId, {
      liked: nextLiked,
      liked_by_current_user: nextLiked,
      likes_count: nextCount,
      _likePending: true,
    });

    try {
      const res = await ajax(endpoint, { type: "POST" });
      const liked = res?.liked === true;
      const likesCount = parseInt(res?.likes_count ?? nextCount, 10);
      this._updateCommentById(commentId, {
        liked,
        liked_by_current_user: liked,
        likes_count: Number.isFinite(likesCount) ? Math.max(0, likesCount) : nextCount,
        _likePending: false,
      });
    } catch (e) {
      this._updateCommentById(commentId, {
        liked: wasLiked,
        liked_by_current_user: wasLiked,
        likes_count: wasCount,
        _likePending: false,
      });
      this.commentsError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t("media_gallery.comment_like_failed");
    }
  }

  @action
  async deleteComment(comment, ev) {
    ev?.stopPropagation?.();
    const publicId = this.previewItem?.public_id;
    const commentId = comment?.id;
    if (!publicId || !commentId || !this.canDeleteComment(comment)) return;

    this.commentsError = "";

    try {
      const res = await ajax(`/media/${publicId}/comments/${commentId}`, { type: "DELETE" });
      this.comments = (this.comments || []).filter((entry) => Number(entry?.id) !== Number(commentId));
      this._syncCommentsCount(publicId, res?.comments_count, res?.last_commented_at);
      this.noticeMessage = I18n.t("media_gallery.comment_deleted");
    } catch (e) {
      this.commentsError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t("media_gallery.comment_delete_failed");
    }
  }

  // -----------------------
  // Report flow
  // -----------------------
  get canReportMedia() {
    return !!(this.canViewMedia && this.reportsConfig?.enabled && this.previewItem?.public_id);
  }

  get isCommentReport() {
    return this.reportTargetType === "comment" && !!this.reportComment?.id;
  }

  get reportReasons() {
    if (this.isCommentReport) {
      return Array.isArray(this.commentsConfig?.report_reasons) && this.commentsConfig.report_reasons.length
        ? this.commentsConfig.report_reasons
        : COMMENT_REPORT_REASON_FALLBACKS;
    }

    return Array.isArray(this.reportsConfig?.reasons) && this.reportsConfig.reasons.length
      ? this.reportsConfig.reasons
      : REPORT_REASON_FALLBACKS;
  }

  get reportModalTitle() {
    return this.isCommentReport ? I18n.t("media_gallery.report_comment_title") : I18n.t("media_gallery.report_item_title");
  }

  get reportIntroTitle() {
    if (this.isCommentReport) {
      return `${I18n.t("media_gallery.report_comment")}: ${this.commentAuthorUsername(this.reportComment)}`;
    }

    return this.reportItem?.title || "";
  }

  get reportIntroBody() {
    return this.isCommentReport ? normalizeNoticeText(this.reportComment?.body, { maxLength: 220 }) : "";
  }

  get reportSubmitDisabled() {
    if (this.reportBusy || !String(this.reportReason || "").trim()) {
      return true;
    }

    if (this.isCommentReport) {
      return !this.reportItem?.public_id || !this.reportComment?.id;
    }

    return !this.reportItem?.public_id;
  }

  @action
  openReportModal(item, ev) {
    ev?.stopPropagation?.();
    if (!this.reportsConfig?.enabled || !item?.public_id) {
      return;
    }

    this.reportOpen = true;
    this.reportItem = item;
    this.reportTargetType = "media";
    this.reportComment = null;
    this.reportReason = (Array.isArray(this.reportsConfig?.reasons) && this.reportsConfig.reasons[0]?.id) || REPORT_REASON_FALLBACKS[0]?.id || "other";
    this.reportMessage = "";
    this.reportBusy = false;
    this.reportError = "";
  }

  @action
  openCommentReportModal(comment, ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();
    if (!this.previewItem?.public_id || !this.canReportComment(comment)) {
      return;
    }

    this.reportOpen = true;
    this.reportItem = this.previewItem;
    this.reportTargetType = "comment";
    this.reportComment = comment;
    this.reportReason = (Array.isArray(this.commentsConfig?.report_reasons) && this.commentsConfig.report_reasons[0]?.id) || COMMENT_REPORT_REASON_FALLBACKS[0]?.id || "other";
    this.reportMessage = "";
    this.reportBusy = false;
    this.reportError = "";
  }

  @action
  closeReportModal() {
    if (this.reportBusy) {
      return;
    }

    this.reportOpen = false;
    this.reportItem = null;
    this.reportTargetType = "media";
    this.reportComment = null;
    this.reportReason = "";
    this.reportMessage = "";
    this.reportBusy = false;
    this.reportError = "";
  }

  @action
  setReportReason(e) {
    const value = normalizePlainTextForSubmit(e?.target?.value, { maxLength: 40, allowNewlines: false });
    const allowed = new Set(this.reportReasons.map((reason) => String(reason.id)));
    this.reportReason = allowed.has(value) ? value : "other";
  }

  @action
  setReportMessage(e) {
    this.reportMessage = normalizePlainTextForTyping(e?.target?.value, {
      maxLength: 1200,
      allowNewlines: true,
    });
  }

  @action
  async submitReport() {
    if (this.reportSubmitDisabled) {
      return;
    }

    const publicId = this.reportItem.public_id;
    const commentId = this.reportComment?.id;
    const isCommentReport = this.isCommentReport;

    this.reportBusy = true;
    this.reportError = "";
    this.noticeMessage = null;
    this.errorMessage = null;

    try {
      const payload = {
        reason: this.reportReason,
      };
      const message = normalizePlainTextForSubmit(this.reportMessage, {
        maxLength: 1200,
        allowNewlines: true,
      });
      if (message) {
        payload.message = message;
      }

      const endpoint = isCommentReport
        ? `/media/${publicId}/comments/${commentId}/report`
        : `/media/${publicId}/report`;
      const res = await ajax(endpoint, { type: "POST", data: payload });

      if (isCommentReport) {
        const messageKey = res?.duplicate ? "media_gallery.report_comment_duplicate" : "media_gallery.report_comment_submitted";
        this.noticeMessage = res?.message || I18n.t(messageKey);
        this._updateCommentById(commentId, {
          reported_by_current_user: true,
          _reportedByMe: true,
          can_report: false,
        });
      } else {
        const messageKey = res?.duplicate ? "media_gallery.report_duplicate" : "media_gallery.report_submitted";
        this.noticeMessage = res?.message || I18n.t(messageKey);
        this._updateItemByPublicId(publicId, { _reportedByMe: true });
        if (this.previewItem?.public_id === publicId) {
          this.previewItem = { ...this.previewItem, _reportedByMe: true };
        }
      }

      this.reportBusy = false;
      this.reportOpen = false;
      this.reportItem = null;
      this.reportTargetType = "media";
      this.reportComment = null;
      this.reportReason = "";
      this.reportMessage = "";
      this.reportError = "";
    } catch (e) {
      this.reportError =
        e?.jqXHR?.responseJSON?.message ||
        e?.jqXHR?.responseJSON?.error ||
        e?.message ||
        I18n.t(isCommentReport ? "media_gallery.report_comment_failed" : "media_gallery.report_failed");
    } finally {
      this.reportBusy = false;
    }
  }

  // -----------------------
  // Like details
  // -----------------------
  canOpenLikeDetails = (item) => {
    const count = parseInt(item?.likes_count || 0, 10) || 0;
    return !!(this.likesConfig?.enabled && item?.can_view_likes === true && item?.public_id && count > 0);
  };

  get hasLikesModalUsers() {
    return Array.isArray(this.likesModalUsers) && this.likesModalUsers.length > 0;
  }

  get likesModalIsEmpty() {
    return this.likesModalLoaded && !this.likesModalLoading && !this.likesModalError && !this.hasLikesModalUsers;
  }

  get likesModalLimitedNotice() {
    const shown = this.likesModalUsers?.length || 0;
    const total = parseInt(this.likesModalTotal || 0, 10) || 0;
    if (!total || shown >= total) return "";

    try {
      return I18n.t("media_gallery.like_details_limited", { shown, total });
    } catch {
      return `Showing ${shown} of ${total} likes.`;
    }
  }

  @action
  async openLikeDetails(item, ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();

    if (!this.canOpenLikeDetails(item) || this.likesModalLoading) return;

    const publicId = item.public_id;
    this.likesModalOpen = true;
    this._setLikeDetailsBodyClass(true);
    this.likesModalItem = item;
    this.likesModalUsers = [];
    this.likesModalTotal = parseInt(item.likes_count || 0, 10) || 0;
    this.likesModalLoading = true;
    this.likesModalLoaded = false;
    this.likesModalError = "";

    try {
      const res = await ajax(`/media/${publicId}/likes`, { type: "GET", data: { limit: 50 } });
      const normalizedUsers = this.normalizeLikeUsersResponse(res);
      const currentUserFallback = this.optimisticCurrentLikeUser(item);

      this.likesModalUsers = normalizedUsers.length
        ? normalizedUsers
        : currentUserFallback
          ? [currentUserFallback]
          : [];
      this.likesModalTotal = parseInt(res?.total ?? this.likesModalUsers.length, 10) || this.likesModalUsers.length;
    } catch (e) {
      this.likesModalUsers = [];
      this.likesModalError = this.likeDetailsErrorMessage(e);
    } finally {
      this.likesModalLoaded = true;
      this.likesModalLoading = false;
    }
  }

  @action
  closeLikeDetails(ev) {
    ev?.preventDefault?.();
    ev?.stopPropagation?.();

    this.likesModalOpen = false;
    this._setLikeDetailsBodyClass(false);
    this.likesModalItem = null;
    this.likesModalUsers = [];
    this.likesModalTotal = 0;
    this.likesModalError = "";
    this.likesModalLoaded = false;
  }

  // -----------------------
  // Like / Unlike
  // -----------------------
  _updateItemByPublicId(publicId, updates) {
    if (!publicId || !this.items?.length) return;

    const idx = this.items.findIndex((it) => it?.public_id === publicId);
    if (idx === -1) return;

    const updated = { ...this.items[idx], ...updates };

    // Reassign array to trigger tracking, but keep other row DOM stable (keyed by public_id).
    this.items = [
      ...this.items.slice(0, idx),
      updated,
      ...this.items.slice(idx + 1),
    ];

    // Keep the preview panel in sync (previewItem is a separate tracked reference).
    if (this.previewOpen && this.previewItem?.public_id === publicId) {
      this.previewItem = updated;
    }
  }

  @action
  async toggleLike(item, ev) {
    ev?.stopPropagation?.();

    const publicId = item?.public_id;
    if (!publicId) return;

    if (item?._likePending) return;

    const wasLiked = !!item.liked;
    const wasCount = parseInt(item.likes_count || 0, 10) || 0;

    const nextLiked = !wasLiked;
    const nextCount = Math.max(0, wasLiked ? wasCount - 1 : wasCount + 1);
    const endpoint = wasLiked ? `/media/${publicId}/unlike` : `/media/${publicId}/like`;

    // Optimistic UI update (instant red heart + count change)
    this._updateItemByPublicId(publicId, {
      liked: nextLiked,
      likes_count: nextCount,
      _likePending: true,
    });

    try {
      const res = await ajax(endpoint, { type: "POST" });
      const serverLiked = res?.liked;
      const serverCount = parseInt(res?.likes_count, 10);
      const updates = { _likePending: false };

      if (serverLiked === true || serverLiked === false) {
        updates.liked = serverLiked;
      }
      if (Number.isFinite(serverCount)) {
        updates.likes_count = Math.max(0, serverCount);
      }
      if (res?.can_view_likes === true || res?.can_view_likes === false) {
        updates.can_view_likes = res.can_view_likes;
      }

      this._updateItemByPublicId(publicId, updates);
    } catch (e) {
      // Roll back on error
      this._updateItemByPublicId(publicId, {
        liked: wasLiked,
        likes_count: wasCount,
        _likePending: false,
      });

      this.errorMessage =
        e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Error";
    }
  }

  // -----------------------
  // Preview (token refresh on error)
  // -----------------------

// Preview sizing + fullscreen helpers
get previewAspectClass() {
  return this.previewAspect ? `is-${this.previewAspect}` : "";
}

get previewPlayerStyle() {
  // Provide numeric aspect ratio to CSS so the player can size itself perfectly for any media.
  const ar = Number(this.previewAr);
  const safeAr = Number.isFinite(ar) && ar > 0 ? Math.min(Math.max(ar, 0.2), 5) : 1;

  let style = `--hb-media-ar: ${safeAr};`;

  if (this.previewPlayerMaxW) {
    style += ` --hb-player-max-w: ${this.previewPlayerMaxW}px;`;
  }

  // For images we add an "ambient" blurred background behind the media
  if (this.previewMediaType === "image" && this.previewStreamUrl) {
    const safeUrl = String(this.previewStreamUrl).replace(/"/g, '\\"');
    style += ` --hb-preview-bg: url("${safeUrl}");`;
  }

  return htmlSafe(style);
}

get previewPanelStyle() {
  const h = Number(this.previewPanelMaxH);
  if (!Number.isFinite(h) || h <= 0) {
    return htmlSafe("");
  }

  return htmlSafe(`--hb-preview-panel-max-h: ${Math.max(260, Math.floor(h))}px;`);
}

  get previewFullscreenActive() {
    return !!(this.previewIsFullscreen || this.previewPseudoFullscreen);
  }

  get previewOverlayVisible() {
    return !!(this.previewOverlay?.enabled && this.previewOverlay?.text && (this.previewMediaType === "video" || this.previewMediaType === "image"));
  }

  get previewOverlayText() {
    return this.previewOverlay?.text || "";
  }

  get previewOverlayPositionEntry() {
    const positions = Array.isArray(this.previewOverlay?.positions) ? this.previewOverlay.positions : [];
    if (!positions.length) {
      return { key: "top_left", offset_y_px: 0 };
    }

    const idx = Math.max(0, Math.min(positions.length - 1, Number(this.previewOverlayPositionIndex) || 0));
    const entry = positions[idx];

    if (typeof entry === "string") {
      return { key: entry || "top_left", offset_y_px: 0 };
    }

    if (entry && typeof entry === "object") {
      return {
        key: String(entry.key || entry.position || "top_left"),
        offset_y_px: Number(entry.offset_y_px) || 0,
      };
    }

    return { key: "top_left", offset_y_px: 0 };
  }

  get previewOverlayStyle() {
    const opacity = Number(this.previewOverlay?.opacity_percent);
    const fontSize = Number(this.previewOverlay?.font_size_px);
    const backgroundEnabled = this.previewOverlay?.background_enabled !== false;
    const backgroundOpacity = Number(this.previewOverlay?.background_opacity_percent);
    const offsetY = Number(this.previewOverlayPositionEntry?.offset_y_px);
    let style = "";

    if (Number.isFinite(opacity) && opacity > 0) {
      style += ` --hb-playback-overlay-opacity: ${Math.max(0.1, Math.min(1, opacity / 100))};`;
    }
    if (Number.isFinite(fontSize) && fontSize > 0) {
      style += ` --hb-playback-overlay-font-size: ${Math.max(10, Math.min(28, fontSize))}px;`;
    }

    if (backgroundEnabled) {
      const normalizedBackgroundOpacity = Number.isFinite(backgroundOpacity)
        ? Math.max(0, Math.min(1, backgroundOpacity / 100))
        : 0.45;
      style += ` --hb-playback-overlay-bg-opacity: ${normalizedBackgroundOpacity};`;
      style += ` --hb-playback-overlay-border-opacity: ${normalizedBackgroundOpacity > 0 ? 0.08 : 0};`;
      style += ` --hb-playback-overlay-backdrop-blur: ${normalizedBackgroundOpacity > 0 ? 2 : 0}px;`;
    } else {
      style += " --hb-playback-overlay-bg-opacity: 0;";
      style += " --hb-playback-overlay-border-opacity: 0;";
      style += " --hb-playback-overlay-backdrop-blur: 0px;";
    }

    if (Number.isFinite(offsetY) && offsetY !== 0) {
      style += ` --hb-playback-overlay-offset-y: ${offsetY}px;`;
    }

    return htmlSafe(style);
  }

  get previewOverlayPositionClass() {
    const key = String(this.previewOverlayPositionEntry?.key || "top_left");
    return `is-${key}`.replace(/_/g, "-");
  }


  _pickPlayerIcon(cacheKey, candidates, fallback) {
    const key = cacheKey || (candidates || []).join("|") || fallback || "";
    if (this._playerIconCache?.has(key)) {
      return this._playerIconCache.get(key);
    }

    let found = fallback;
    for (const c of candidates || []) {
      if (iconAvailable(c)) {
        found = c;
        break;
      }
    }

    this._playerIconCache?.set(key, found);
    return found;
  }

  get fullscreenEnterIcon() {
    return this._pickPlayerIcon("fsEnter", FULLSCREEN_ENTER_ICON_CANDIDATES, "expand");
  }

  get fullscreenExitIcon() {
    return this._pickPlayerIcon("fsExit", FULLSCREEN_EXIT_ICON_CANDIDATES, "compress");
  }

  get volumeOnIcon() {
    return this._pickPlayerIcon("volOn", VOLUME_ON_ICON_CANDIDATES, "volume-up");
  }

  get volumeOffIcon() {
    return this._pickPlayerIcon("volOff", VOLUME_OFF_ICON_CANDIDATES, "volume-mute");
  }

  _normalizePreviewVolume(value, fallback = 1) {
    const v = Number(value);
    if (!Number.isFinite(v)) return fallback;
    return Math.max(0, Math.min(1, v));
  }

_setPreviewAspect(width, height) {
  const w = Number(width);
  const h = Number(height);
  if (!Number.isFinite(w) || !Number.isFinite(h) || w <= 0 || h <= 0) return;

  const ratio = w / h;
  this.previewAr = ratio;

  // A little fuzzy on purpose so "almost square" doesn't jump around
  if (ratio > 1.12) this.previewAspect = "landscape";
  else if (ratio < 0.88) this.previewAspect = "portrait";
  else this.previewAspect = "square";
}


  _schedulePreviewMeasure() {
    if (!this.previewOpen) return;

    if (this._previewMeasureRaf) {
      cancelAnimationFrame(this._previewMeasureRaf);
      this._previewMeasureRaf = null;
    }

    this._previewMeasureRaf = requestAnimationFrame(() => {
      this._previewMeasureRaf = null;
      this._measurePreviewPlayerMaxW();
    });
  }

  _measurePreviewPlayerMaxW() {
    // Measure the available width for the media column so the player never overlaps the right panel.
    const fsEl = document.fullscreenElement || document.webkitFullscreenElement;
    // When the player is in fullscreen, the surrounding modal layout may report 0px widths.
    // Avoid writing a tiny max-width (e.g. 240px) that would persist after exiting fullscreen.
    if (fsEl && (fsEl.classList?.contains("hb-media-preview__player") || fsEl.closest?.(".hb-media-library-modal"))) {
      return;
    }

    const previewEl = document.querySelector(".hb-media-library-modal .hb-media-preview");
    const mediaEl = previewEl?.querySelector?.(".hb-media-preview__media");
    if (!previewEl || !mediaEl) return;

    const panelEl = previewEl.querySelector(".hb-media-preview__panel");
    const previewRect = previewEl.getBoundingClientRect();
    if (!previewRect || previewRect.width < 200) return;
    const previewStyle = window.getComputedStyle(previewEl);
    const gap = parseFloat(previewStyle.columnGap) || 0;

    let availableW = previewRect.width;

    // If we're in two-column layout, subtract the panel width.
    if (panelEl) {
      const panelRect = panelEl.getBoundingClientRect();
      const cols = (previewStyle.gridTemplateColumns || "").trim().split(/\s+/);

      if (cols.length > 1 && panelRect.width > 0) {
        availableW = Math.max(240, Math.floor(previewRect.width - panelRect.width - gap));
      }
    }

    const mediaStyle = window.getComputedStyle(mediaEl);
    const padLeft = parseFloat(mediaStyle.paddingLeft) || 0;
    const padRight = parseFloat(mediaStyle.paddingRight) || 0;

    const maxW = Math.max(240, Math.floor(availableW - padLeft - padRight));

    if (this.previewPlayerMaxW !== maxW) {
      this.previewPlayerMaxW = maxW;
    }

    // Keep the right comments/details column tied to the actual media-card height.
    // Without this, many comments can make the whole modal taller than the video,
    // leaving a large empty area below the media column. On the mobile single-column
    // layout we intentionally leave the panel unconstrained so the page can scroll.
    const mediaRect = mediaEl.getBoundingClientRect();
    const isTwoColumn = panelEl && panelEl.getBoundingClientRect().width > 0 && availableW < previewRect.width;
    const nextPanelH = isTwoColumn && mediaRect?.height > 0
      ? Math.max(260, Math.floor(mediaRect.height))
      : null;

    if (this.previewPanelMaxH !== nextPanelH) {
      this.previewPanelMaxH = nextPanelH;
    }
  }


  @action
  onWindowResize() {
    if (!this.previewOpen) return;
    this._schedulePreviewMeasure();
  }

@action
onPreviewImageLoad(e) {
  const img = e?.target;
  // Cache player wrapper so fullscreen toggling works for images too.
  this._previewPlayerEl = img?.closest?.(".hb-media-preview__player") || null;
  this._setPreviewAspect(img?.naturalWidth, img?.naturalHeight);
  this._schedulePreviewMeasure();
}

@action
onPreviewPosterLoad(e) {
  // Used for video posters: set the aspect ratio from the thumbnail so the player
  // size matches BEFORE the user presses play.
  const img = e?.target;
  if (!img) return;
  this._setPreviewAspect(img?.naturalWidth, img?.naturalHeight);
  this._schedulePreviewMeasure();
}

@action
onPreviewLoadedData() {
  // After the first frame is available, we can hide the poster permanently.
  this.previewHasLoadedData = true;
}

@action
onPreviewVideoMeta(e) {
  const v = e?.target;
    this._previewMediaEl = v || null;
    this._previewPlayerEl = v?.closest?.(".hb-media-preview__player") || null;

  this._setPreviewAspect(v?.videoWidth, v?.videoHeight);
    this.previewDuration = Number.isFinite(v?.duration) ? v.duration : 0;
    this.previewCurrentTime = Number.isFinite(v?.currentTime) ? v.currentTime : 0;
    this.previewMuted = !!v?.muted || v?.volume === 0;
    const vv = this._normalizePreviewVolume(v?.volume, this.previewVolume);
    this.previewVolume = vv;
    if (vv > 0) {
      this._previewLastVolume = vv;
    }
    this.previewIsPlaying = !v?.paused;
  this._schedulePreviewMeasure();
}

  @action
  onPreviewAudioMeta(e) {
    const a = e?.target;
    this._previewMediaEl = a || null;
    this._previewPlayerEl = a?.closest?.(".hb-media-preview__player") || null;
    // Audio has no intrinsic dimensions; keep preview consistent with thumbnails (16:9)
    // so the placeholder artwork fits nicely.
    this._setPreviewAspect(16, 9);
    this._schedulePreviewMeasure();
    this.previewDuration = Number.isFinite(a?.duration) ? a.duration : 0;
    this.previewCurrentTime = Number.isFinite(a?.currentTime) ? a.currentTime : 0;
    this.previewMuted = !!a?.muted || a?.volume === 0;
    const av = this._normalizePreviewVolume(a?.volume, this.previewVolume);
    this.previewVolume = av;
    if (av > 0) {
      this._previewLastVolume = av;
    }
    this.previewIsPlaying = !a?.paused;
  }

  get previewHasDuration() {
    return Number.isFinite(this.previewDuration) && this.previewDuration > 0;
  }

  @action
  onPreviewTimeUpdate(e) {
    const el = e?.target;
    if (!el) return;
    // Only update from the element if it matches the current preview media.
    if (this._previewMediaEl && el !== this._previewMediaEl) return;
    this.previewCurrentTime = Number.isFinite(el.currentTime) ? el.currentTime : 0;
    if (Number.isFinite(el.duration)) {
      this.previewDuration = el.duration;
    }
    this._enforcePreviewHlsBufferGuard();
  }

  @action
  onPreviewSeeking() {
    // If the guard stopped loading near the previous playhead, a seek should
    // immediately restart loading at the new position.
    this._enforcePreviewHlsBufferGuard({ forceResume: true });
  }

  @action
  onPreviewWaiting() {
    this._enforcePreviewHlsBufferGuard({ forceResume: true });
  }

  @action
  onPreviewPlay() {
    this.previewIsPlaying = true;
    this._stopPreviewIdleRevokeTimer();
    this._resumePreviewHlsLoadingAfterPause();
    this._startPreviewHlsBufferGuardTimer();
    this._enforcePreviewHlsBufferGuard({ forceResume: true });
    this._startPreviewHeartbeat();
  }

  @action
  onPreviewPause() {
    this.previewIsPlaying = false;
    this._stopPreviewHlsLoadingWhilePaused();
    this._stopPreviewHeartbeat();
    this._startPreviewIdleRevokeTimer();
  }

  @action
  onPreviewEnded() {
    this.previewIsPlaying = false;
    this._stopPreviewHlsBufferGuardTimer();
    this._stopPreviewHeartbeat();
    this._stopPreviewIdleRevokeTimer();

    // Best-effort: revoke the token at the end so it can't be reused for casual downloading.
    this._previewRevokePromise = this._revokePreviewToken();

    // Clear the stream URL so pressing play again will request a fresh token.
    this.previewStreamUrl = null;
    this._previewStreamToken = null;

    // Fully clear the media source (also destroys any hls.js instance) so replay
    // can fetch and attach a fresh tokenized URL.
    try {
      this._clearPreviewMediaSource();
    } catch {
      // ignore
    }

    this.previewCurrentTime = 0;
    this.previewHasLoadedData = false;
  }

  @action
  onPreviewVolumeChange(e) {
    const el = e?.target;
    if (!el) return;
    if (this._previewMediaEl && el !== this._previewMediaEl) return;

    const volume = this._normalizePreviewVolume(el.volume, this.previewVolume);
    this.previewVolume = volume;
    this.previewMuted = !!el.muted || volume === 0;

    if (!el.muted && volume > 0) {
      this._previewLastVolume = volume;
    }
  }

  
@action
async togglePreviewPlayback(e) {
  e?.preventDefault?.();
  e?.stopPropagation?.();

  const el = this._previewMediaEl;
  if (!el) return;

  const mt = this.previewMediaType;

  // Treat "ended" as a replay request: restart from 0 and always request a fresh token.
  // We don't change the label (still "Play"), but behavior is "Replay".
  const replayRequested =
    !!el.ended ||
    (this.previewHasDuration &&
      this.previewDuration > 0 &&
      this.previewCurrentTime >= this.previewDuration - 0.05);

  if (replayRequested) {
    this.previewIsPlaying = false;
    this.previewCurrentTime = 0;
    this.previewHasLoadedData = false;

    // Make sure the element isn't stuck at the end.
    try {
      el.pause?.();
    } catch {
      // ignore
    }
    try {
      el.currentTime = 0;
    } catch {
      // ignore
    }

    // Force a new token for audio/video replays.
    if (mt === "video" || mt === "audio") {
      this.previewStreamUrl = null;
      this._previewStreamToken = null;

      // Also clear any previous src so the next play definitely uses the new token.
      try {
        this._clearPreviewMediaSource();
      } catch {
        // ignore
      }
    }
  }

  // Pause/Play toggle
  if (!el.paused && !el.ended) {
    try {
      el.pause?.();
    } catch {
      // ignore
    }
    return;
  }

  this._stopPreviewIdleRevokeTimer();

  // For audio/video: delay token creation until the user explicitly presses Play.
  if ((mt === "video" || mt === "audio") && !this.previewStreamUrl) {
    if (this.previewStreamLoading) return;

    this.previewStreamLoading = true;
    this.errorMessage = null;

    // If we just revoked a previous token (ended/close), wait briefly so
    // max-active-token limits don't spuriously block the new token.
    try {
      const p = this._previewRevokePromise;
      if (p && typeof p.then === "function") {
        await Promise.race([p, new Promise((r) => setTimeout(r, 1200))]);
      }
    } catch {
      // ignore
    }

    try {
      await this.fetchPreviewStreamUrl({ resetRetry: true });
    } catch (err) {
      const status = err?.jqXHR?.status;
      const msg =
        err?.jqXHR?.responseJSON?.errors?.join(", ") || err?.message || "Error";

      if (status === 429) {
        // Keep UI consistent: show as a notice (English messages come from the server).
        this.noticeMessage =
          msg ||
          "Playback blocked: too many active sessions. Close another player and try again.";
        this.previewStreamUrl = null;
        this._previewStreamToken = null;
      } else {
        this.errorMessage = msg;
      }
    } finally {
      this.previewStreamLoading = false;
    }
  }

  // Attach the stream URL to the element after the explicit user gesture.
  if (mt === "video" || mt === "audio") {
    if (!this.previewStreamUrl) return;

    // HLS: use native support when available, otherwise hls.js.
    if (mt === "video" && this._isHlsUrl(this.previewStreamUrl)) {
      if (!this._previewSourceAttached) {
        const sourceUrl = this.previewStreamUrl;
        let ok = false;
        try {
          ok = await this._attachHlsToPreview(sourceUrl);
        } catch {
          ok = false;
        }

        // The script may load asynchronously, including on Firefox Android
        // devices that previously attached native HLS immediately.
        if (!this.previewOpen || this._previewMediaEl !== el || this.previewStreamUrl !== sourceUrl) return;

        if (!ok) {
          // If HLS cannot be attached (no native support, hls.js blocked, fatal manifest error),
          // fall back to the tokenized MP4 stream.
          await this._fallbackPreviewToStream({ reason: "hls_attach_failed" });
          return;
        }
      }
    } else {

      try {
        const current = el.currentSrc || el.getAttribute?.("src") || "";

        // currentSrc can remain populated even after clearing/removing src.
        // Compare tokens rather than raw strings because currentSrc can be absolute.
        const currentToken = this._extractTokenFromStreamUrl(current);
        const desiredToken =
          this._previewStreamToken || this._extractTokenFromStreamUrl(this.previewStreamUrl);

        if (!current || !currentToken || !desiredToken || currentToken !== desiredToken) {
          el.src = this.previewStreamUrl;
          this._previewSourceAttached = true;
          // Reset the element state so replay is reliable across browsers.
          try {
            el.currentTime = 0;
          } catch {
            // ignore
          }
          el.load?.();
        }
      } catch {
        // ignore
      }
    }
  }

  this._restorePreviewIdleResumeTime(el);

  try {
    const p = el.play?.();
    if (p && typeof p.catch === "function") p.catch(() => {});
  } catch {
    // ignore
  }
}

@action
seekPreview(e) {
    const el = this._previewMediaEl;
    if (!el) return;
    const v = Number(e?.target?.value);
    if (!Number.isFinite(v)) return;
    try {
      el.currentTime = Math.max(0, v);
      this.previewCurrentTime = el.currentTime;
      this._enforcePreviewHlsBufferGuard({ forceResume: true });
    } catch {
      // ignore
    }
  }

  @action
  setPreviewVolume(e) {
    e?.stopPropagation?.();

    const el = this._previewMediaEl;
    const volume = this._normalizePreviewVolume(e?.target?.value, this.previewVolume);

    this.previewVolume = volume;
    if (volume > 0) {
      this._previewLastVolume = volume;
    }

    if (!el) return;

    try {
      el.volume = volume;
      el.muted = volume === 0;
      this.previewMuted = !!el.muted || volume === 0;
    } catch {
      // Some mobile browsers do not allow script-controlled volume.
      // Keep mute/unmute available and leave hardware volume control to the device.
    }
  }

  @action
  togglePreviewMute(e) {
    e?.preventDefault?.();
    e?.stopPropagation?.();

    const el = this._previewMediaEl;
    if (!el) return;

    try {
      const isMuted = !!el.muted || el.volume === 0;

      if (isMuted) {
        // Unmute
        el.muted = false;

        const restore =
          Number.isFinite(this._previewLastVolume) && this._previewLastVolume > 0
            ? this._previewLastVolume
            : 1;

        if (el.volume === 0) {
          el.volume = restore;
        }

        // Some browsers keep muted after volume changes, so force it off.
        el.muted = false;
      } else {
        // Mute (store last non-zero volume so we can restore later)
        const v = Number(el.volume);
        if (Number.isFinite(v) && v > 0) {
          this._previewLastVolume = v;
        }
        el.muted = true;
      }

      const volume = this._normalizePreviewVolume(el.volume, this.previewVolume);
      this.previewVolume = volume;
      this.previewMuted = !!el.muted || volume === 0;
    } catch {
      // ignore
    }
  }

  _getFullscreenElement() {
    const doc = document;
    return doc.fullscreenElement || doc.webkitFullscreenElement || doc.mozFullScreenElement || doc.msFullscreenElement;
  }

  async _requestFullscreen(target) {
    if (!target) return false;

    const fn =
      target.requestFullscreen ||
      target.webkitRequestFullscreen ||
      target.mozRequestFullScreen ||
      target.msRequestFullscreen;

    if (typeof fn !== "function") return false;

    try {
      const res = fn.call(target);
      if (res && typeof res.catch === "function") {
        await res.catch(() => {});
      }
      return true;
    } catch {
      return false;
    }
  }

  @action
  async togglePreviewFullscreen(e) {
    e?.preventDefault?.();
    e?.stopPropagation?.();

    const doc = document;
    const fsEl = this._getFullscreenElement();

    // Exit fullscreen (real or pseudo)
    if (fsEl || this.previewPseudoFullscreen) {
      if (fsEl) {
        const exit =
          doc.exitFullscreen ||
          doc.webkitExitFullscreen ||
          doc.mozCancelFullScreen ||
          doc.msExitFullscreen;

        try {
          exit?.call(doc);
        } catch {
          // ignore
        }
      }

      this.previewPseudoFullscreen = false;
      return;
    }

    const media = this._previewMediaEl;

    // iOS Safari uses a separate API for fullscreen video.
    if (media?.webkitEnterFullscreen) {
      try {
        media.webkitEnterFullscreen();
        return;
      } catch {
        // ignore
      }
    }

    // Prefer fullscreening the preview player wrapper (so we can style :fullscreen reliably)
    const player = this._previewPlayerEl || media?.closest?.(".hb-media-preview__player") || null;

    const candidates = [player, media].filter(Boolean);

    for (const target of candidates) {
      // eslint-disable-next-line no-await-in-loop
      const ok = await this._requestFullscreen(target);
      if (ok) return;
    }

    // If Fullscreen API is not available/denied, fall back to CSS-based pseudo fullscreen.
    this.previewPseudoFullscreen = true;
    setTimeout(() => this._schedulePreviewMeasure(), 50);
  }

  @action
  onFullscreenChange() {
    const doc = document;
    const fsEl = this._getFullscreenElement();
    const wasFullscreen = this.previewIsFullscreen;
    this.previewIsFullscreen = !!fsEl;
    if (this.previewIsFullscreen) {
      this.previewPseudoFullscreen = false;
    }

    // After exiting fullscreen (ESC), re-measure available space so the player snaps back.
    if (wasFullscreen && !this.previewIsFullscreen) {
      setTimeout(() => this._schedulePreviewMeasure(), 50);
    }
  }

  @action
  onOverlayKeydown(e) {
    const k = e?.key;
    if (k === "Enter" || k === " ") {
      this.togglePreviewPlayback(e);
    }
  }

  @action
  stopEvent(e) {
    e?.stopPropagation?.();
  }

  @action
  blockContextMenu(e) {
    e?.preventDefault?.();
    e?.stopPropagation?.();
    return false;
  }

  @action
  blockRightMouseDown(e) {
    // button === 2 is right click.
    if (e?.button === 2) {
      e?.preventDefault?.();
      e?.stopPropagation?.();
      return false;
    }
    return true;
  }

@action
toggleImageFullscreen(e) {
  // Reuse the shared fullscreen logic (includes pseudo-fullscreen fallback).
  return this.togglePreviewFullscreen(e);
}

  _extractTokenFromStreamUrl(url) {
    if (!url) return null;

    const u = String(url);

    // Stream style: /media/stream/<token>
    let m = u.match(/\/media\/stream\/([^/?#]+)/);
    if (m) return m[1];

    // HLS style: ?token=<token>
    m = u.match(/[?&]token=([^&#]+)/);
    if (m) {
      try {
        return decodeURIComponent(m[1]);
      } catch {
        return m[1];
      }
    }

    return null;
  }

  _isHlsUrl(url) {
    return /\.m3u8(\?|$)/i.test(String(url || ""));
  }

  _getThemeSetting(key, fallback = null) {
    const isBlank = (value) => {
      if (value === undefined || value === null) return true;
      if (typeof value === "string") return value.trim() === "";
      if (Array.isArray(value)) return value.length === 0;
      return false;
    };

    try {
      const themeValue = this.themeSettings?.getSetting?.(key);
      if (!isBlank(themeValue)) return themeValue;
    } catch {
      // fall through to global theme-component settings
    }

    try {
      if (typeof settings !== "undefined") {
        const globalValue = settings?.[key];
        if (!isBlank(globalValue)) return globalValue;
      }
    } catch {
      // ignore
    }

    try {
      const directValue = this.themeSettings?.[key];
      if (!isBlank(directValue)) return directValue;
    } catch {
      // ignore
    }

    return fallback;
  }

  _themeSettingEnabled(key, fallback = true) {
    return settingEnabled(this._getThemeSetting(key, fallback), fallback);
  }

  _themeIntegerSetting(key, { defaultValue, min, max }) {
    return parseBoundedInteger(this._getThemeSetting(key, defaultValue), {
      defaultValue,
      min,
      max,
    });
  }

  _hlsConservativeBufferingEnabled() {
    return this._themeSettingEnabled("hls_conservative_buffering_enabled", true);
  }

  _hlsFirefoxAndroidCompatibilityEnabled() {
    return isFirefoxOnAndroid() &&
      this._themeSettingEnabled("hls_firefox_android_compatibility_mode", true);
  }

  _hlsActiveBufferGuardEnabled() {
    // Keep hls.js's configured buffer caps, but avoid aborting/restarting its
    // fragment loader and transmuxer during normal Firefox Android playback.
    return this._hlsConservativeBufferingEnabled() &&
      !this._hlsFirefoxAndroidCompatibilityEnabled();
  }

  _hlsStopLoadOnPauseEnabled() {
    return this._themeSettingEnabled("hls_stop_load_on_pause", true);
  }

  _previewHlsConfig(debug) {
    const config = { debug };

    if (!this._hlsConservativeBufferingEnabled()) {
      return config;
    }

    const maxBufferLength = this._themeIntegerSetting("hls_max_buffer_length_seconds", {
      defaultValue: 18,
      min: 6,
      max: 120,
    });
    const maxMaxBufferLength = this._themeIntegerSetting("hls_max_max_buffer_length_seconds", {
      defaultValue: 36,
      min: Math.max(12, maxBufferLength),
      max: 300,
    });
    const maxBufferSizeMb = this._themeIntegerSetting("hls_max_buffer_size_mb", {
      defaultValue: 20,
      min: 4,
      max: 200,
    });
    const backBufferLength = this._themeIntegerSetting("hls_back_buffer_length_seconds", {
      defaultValue: 30,
      min: 0,
      max: 300,
    });

    return {
      ...config,
      // Keep the original, proven startup model: hls.js may auto-start after
      // MANIFEST_PARSED. We only cap how far it is allowed to buffer.
      autoStartLoad: true,
      startFragPrefetch: false,
      maxBufferLength,
      maxMaxBufferLength,
      maxBufferSize: maxBufferSizeMb * BYTES_PER_MB,
      backBufferLength,
    };
  }

  _previewHlsForwardBufferSeconds() {
    const el = this._previewMediaEl;
    if (!el || !el.buffered) return 0;

    const currentTime = Number(el.currentTime);
    if (!Number.isFinite(currentTime)) return 0;

    try {
      const ranges = el.buffered;
      for (let i = 0; i < ranges.length; i += 1) {
        const start = Number(ranges.start(i));
        const end = Number(ranges.end(i));
        if (!Number.isFinite(start) || !Number.isFinite(end)) continue;
        // Use a small tolerance because browsers can report the playhead a few
        // milliseconds outside the buffered range boundary.
        if (start <= currentTime + 0.25 && end >= currentTime - 0.25) {
          return Math.max(0, end - currentTime);
        }
      }
    } catch {
      // ignore
    }

    return 0;
  }

  _previewHlsBufferGuardThresholds() {
    const high = this._themeIntegerSetting("hls_max_buffer_length_seconds", {
      defaultValue: 18,
      min: 6,
      max: 120,
    });
    const low = Math.max(3, Math.min(high - 2, Math.floor(high * 0.5)));
    return { high, low };
  }

  _stopPreviewHlsBufferGuardTimer() {
    if (this._previewHlsBufferGuardTimer) {
      clearInterval(this._previewHlsBufferGuardTimer);
      this._previewHlsBufferGuardTimer = null;
    }
  }

  _startPreviewHlsBufferGuardTimer() {
    if (!this._hlsActiveBufferGuardEnabled()) return;
    if (!this._previewHls || !this._previewIsHls) return;
    if (this._previewHlsBufferGuardTimer) return;

    this._previewHlsBufferGuardTimer = setInterval(() => {
      this._enforcePreviewHlsBufferGuard();
    }, 500);
  }

  _enforcePreviewHlsBufferGuard({ forceResume = false } = {}) {
    if (!this._hlsActiveBufferGuardEnabled()) return;
    if (!this._previewHls || !this._previewIsHls) return;

    const el = this._previewMediaEl;
    if (!el || el.ended) return;

    const { high, low } = this._previewHlsBufferGuardThresholds();
    const forward = this._previewHlsForwardBufferSeconds();
    const debug = !!this._getThemeSetting("hls_debug", false);

    // Never let the buffer guard resume loading while pause-control is the
    // reason loading was stopped. Play/resume owns that transition.
    if (this._previewHlsStoppedByPause) return;

    if (!el.paused && !el.seeking && forward >= high) {
      if (!this._previewHlsStoppedByBufferGuard) {
        try {
          this._previewHls.stopLoad?.();
          this._previewHlsStoppedByBufferGuard = true;
          mediaGalleryDebugLog(debug, "hls.js buffer guard stopLoad", { forward, high, low });
        } catch {
          // ignore
        }
      }
      return;
    }

    if (this._previewHlsStoppedByBufferGuard && (forceResume || el.seeking || forward <= low)) {
      try {
        const position = Number.isFinite(el.currentTime) ? el.currentTime : -1;
        this._previewHls.startLoad?.(position);
        this._previewHlsStoppedByBufferGuard = false;
        mediaGalleryDebugLog(debug, "hls.js buffer guard startLoad", { forward, high, low, position });
      } catch {
        // ignore
      }
    }
  }

  _stopPreviewHlsLoadingWhilePaused() {
    if (!this._previewHls || !this._hlsStopLoadOnPauseEnabled()) return;

    const el = this._previewMediaEl;
    if (!el || !this._previewIsHls || el.ended) return;

    try {
      this._previewHls.stopLoad?.();
      this._previewHlsStoppedByPause = true;
      this._previewHlsStoppedByBufferGuard = false;
      this._stopPreviewHlsBufferGuardTimer();
      mediaGalleryDebugLog(!!this._getThemeSetting("hls_debug", false), "hls.js stopLoad on pause");
    } catch {
      // ignore
    }
  }

  _resumePreviewHlsLoadingAfterPause() {
    if (!this._previewHls || !this._previewHlsStoppedByPause) return;

    const el = this._previewMediaEl;
    if (!el || !this._previewIsHls) return;

    try {
      const position = Number.isFinite(el.currentTime) ? el.currentTime : -1;
      this._previewHls.startLoad?.(position);
      this._previewHlsStoppedByPause = false;
      this._previewHlsStoppedByBufferGuard = false;
      this._startPreviewHlsBufferGuardTimer();
      mediaGalleryDebugLog(!!this._getThemeSetting("hls_debug", false), "hls.js startLoad after pause", position);
    } catch {
      // ignore
    }
  }

  _destroyPreviewHls() {
    this._stopPreviewHlsBufferGuardTimer();
    this._previewHlsStoppedByBufferGuard = false;
    this._previewHlsStoppedByPause = false;

    if (this._previewHls) {
      try {
        this._previewHls.destroy?.();
      } catch {
        // ignore
      }
    }
    this._previewHls = null;
    this._previewHlsStoppedByPause = false;
  }

  _clearPreviewMediaSource() {
    this._destroyPreviewHls();
    const el = this._previewMediaEl;
    if (el) {
      try {
        el.pause?.();
      } catch {
        // ignore
      }

      try {
        el.removeAttribute?.("src");
        el.src = "";
        el.load?.();
      } catch {
        // ignore
      }
    }

    this._previewSourceAttached = false;
    this._previewIsHls = false;
  }

  async _attachHlsToPreview(url) {
    const el = this._previewMediaEl;
    if (!el || !url) return false;

    const preferNative = !!this._getThemeSetting("hls_prefer_native", true);
    const nativeAvailable = preferNative && canPlayNativeHls(el);
    const androidCompatibility = this._hlsFirefoxAndroidCompatibilityEnabled();
    const debug = !!this._getThemeSetting("hls_debug", false);
    const attachNative = () => {
      this._destroyPreviewHls();
      el.src = url;
      this._previewSourceAttached = true;
      mediaGalleryDebugLog(debug, "Native HLS playback");
      return true;
    };

    if (nativeAvailable && !androidCompatibility) {
      return attachNative();
    }

    // Prefer hls.js on Firefox Android so its buffer policy also applies when
    // Gecko reports native HLS support. If an approved script is unavailable,
    // retain the original native-HLS path (never force a direct MP4 stream).
    const nativeFallback = androidCompatibility && nativeAvailable;
    const isCurrentPreview = () => this.previewOpen &&
      this._previewMediaEl === el && this.previewStreamUrl === url;
    if (androidCompatibility) {
      mediaGalleryDebugLog(debug, "Firefox Android HLS compatibility mode", {
        activeBufferGuard: false,
        nativeFallback,
      });
    }

    // Load hls.js for browsers without native support, or Android compatibility.
    const hlsUrl = this._getThemeSetting("hls_js_url", DEFAULT_HLS_JS_URL);
    const fallbackUrls = this._getThemeSetting("hls_js_fallback_urls", "");
    const allowedPrefixes = this._getThemeSetting("hls_js_allowed_url_prefixes", DEFAULT_HLS_JS_ALLOWED_URL_PREFIXES);
    const rawIntegrity = this._getThemeSetting("hls_js_integrity", "");
    const integrity = normalizeHlsScriptIntegrity(rawIntegrity);
    const candidates = hlsScriptCandidates(hlsUrl, fallbackUrls);

    if (integrity === null) {
      if (nativeFallback) return attachNative();
      this.errorMessage =
        "HLS playback is blocked because the configured hls.js integrity value is invalid. Use a sha256-, sha384-, or sha512- Subresource Integrity value, or leave the field empty to disable integrity checking.";
      mediaGalleryDebugLog(debug, "Invalid hls.js integrity setting");
      return false;
    }

    if (!candidates.length) {
      if (nativeFallback) return attachNative();
      this.errorMessage =
        "HLS playback needs hls.js in this browser, but no hls.js URL is configured.";
      mediaGalleryDebugLog(debug, "No hls.js candidates configured", { hlsUrl, fallbackUrls });
      return false;
    }

    let lastLoadError = null;
    let attemptedAllowedCandidate = false;
    let supportedHls = null;

    for (const candidate of candidates) {
      if (!hlsScriptUrlAllowed(candidate, allowedPrefixes)) {
        mediaGalleryDebugLog(debug, "Blocked hls.js candidate by allowlist", { candidate, allowedPrefixes });
        continue;
      }

      attemptedAllowedCandidate = true;

      try {
        mediaGalleryDebugLog(debug, "Loading hls.js candidate", {
          candidate,
          integrityEnabled: !!integrity,
        });
        await loadScriptOnce(candidate, integrity);
        if (!isCurrentPreview()) return false;
      } catch (e) {
        if (!isCurrentPreview()) return false;
        lastLoadError = e;
        mediaGalleryDebugLog(debug, "Failed to load hls.js candidate", candidate, e?.message || e);
        continue;
      }

      const CandidateHls = window?.Hls;
      if (CandidateHls?.isSupported?.()) {
        supportedHls = CandidateHls;
        mediaGalleryDebugLog(debug, "hls.js ready", CandidateHls.version || "unknown");
        break;
      }

      mediaGalleryDebugLog(debug, "hls.js candidate loaded but Hls.isSupported() is false", candidate);
    }

    // For the new compatibility path, use only a successfully loaded, allowed
    // candidate. Do not use a pre-existing global after a failed SRI check.
    const Hls = androidCompatibility ? supportedHls : window?.Hls;
    if (!Hls || !Hls.isSupported?.()) {
      if (nativeFallback) return attachNative();
      // No usable HLS player under the current configuration.
      if (attemptedAllowedCandidate && integrity && lastLoadError) {
        this.errorMessage =
          "This video cannot be played right now. The secure video player could not be loaded because its Subresource Integrity (SRI) check failed. Please refresh the page and try again. If the problem continues, contact the administrators and include a screenshot of this message.";
      } else if (attemptedAllowedCandidate) {
        this.errorMessage = `HLS playback needs hls.js in this browser, but hls.js could not be loaded or is not supported.${lastLoadError?.message ? ` Last load error: ${lastLoadError.message}` : ""}`;
      } else {
        this.errorMessage =
          "HLS playback script URL is not allowed by the component allowlist. Ask an administrator to update hls_js_url or hls_js_allowed_url_prefixes.";
      }
      return false;
    }

    this._destroyPreviewHls();
    let hls;
    try {
      hls = new Hls(this._previewHlsConfig(debug));
      this._previewHls = hls;
      hls.attachMedia(el);
    } catch (e) {
      // A reported MSE capability does not guarantee successful initialization.
      // Fall back only to the same native HLS source previously allowed here.
      if (nativeFallback) return attachNative();
      throw e;
    }
    hls.on(Hls.Events.MEDIA_ATTACHED, () => {
      try {
        hls.loadSource(url);
      } catch {
        // ignore
      }
    });

    hls.on(Hls.Events.ERROR, async (_evt, data) => {
      // If fatal, destroy and fall back to MP4 stream (best-effort).
      if (data?.fatal) {
        this._destroyPreviewHls();
        await this._fallbackPreviewToStream({ reason: `hls_fatal_${data?.type || "error"}` });
      }
    });

    if (Hls.Events.FRAG_BUFFERED) {
      hls.on(Hls.Events.FRAG_BUFFERED, () => {
        this._enforcePreviewHlsBufferGuard();
      });
    }

    if (Hls.Events.BUFFER_APPENDED) {
      hls.on(Hls.Events.BUFFER_APPENDED, () => {
        this._enforcePreviewHlsBufferGuard();
      });
    }

    this._previewSourceAttached = true;
    this._previewIsHls = true;
    this._previewHlsStoppedByPause = false;
    return true;
  }

  async _fallbackPreviewToStream({ reason } = {}) {
    if (this._previewTriedStreamFallback) return false;
    if (!this.previewOpen) return false;

    const el = this._previewMediaEl;
    const publicId = this.previewItem?.public_id;
    if (!el || !publicId) return false;

    const security = this._previewSecurity || {};
    const hlsOnly = !!security.hls_only || security.stream_fallback_allowed === false;

    this._previewTriedStreamFallback = true;

    // Revoke the HLS token so it can't be reused, whether we fall back or block fallback.
    try {
      this._previewRevokePromise = this._revokePreviewToken();
    } catch {
      // ignore
    }

    this._stopPreviewHeartbeat();
    this._stopPreviewIdleRevokeTimer();

    try {
      this._clearPreviewMediaSource();
    } catch {
      // ignore
    }

    this.previewStreamUrl = null;
    this._previewStreamToken = null;
    this._previewSourceAttached = false;
    this._previewIsHls = false;

    if (hlsOnly) {
      this.errorMessage =
        this.errorMessage ||
        "This video requires protected HLS playback. HLS could not be started in this browser.";
      return false;
    }

    try {
      await this.fetchPreviewStreamUrl({ resetRetry: true, forceStream: true });
    } catch (e) {
      this.errorMessage =
        e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Error";
      return false;
    }

    if (!this.previewStreamUrl) return false;

    try {
      el.src = this.previewStreamUrl;
      this._previewSourceAttached = true;
      try {
        el.currentTime = 0;
      } catch {
        // ignore
      }
      el.load?.();
    } catch {
      // ignore
    }

    try {
      const p = el.play?.();
      if (p && typeof p.catch === "function") p.catch(() => {});
    } catch {
      // ignore
    }

    return true;
  }

  _idleRevokeOnPauseEnabled() {
    return this._themeSettingEnabled("idle_revoke_on_pause_enabled", true);
  }

  _idleRevokePauseSeconds() {
    return this._themeIntegerSetting("idle_revoke_pause_seconds", {
      defaultValue: 120,
      min: 30,
      max: 900,
    });
  }

  _startPreviewIdleRevokeTimer() {
    this._stopPreviewIdleRevokeTimer();
    if (!this._idleRevokeOnPauseEnabled()) return;
    if (!this.previewOpen) return;
    if (!this._previewStreamToken) return;
    const el = this._previewMediaEl;
    if (!el || !el.paused || el.ended) return;
    const mt = this.previewMediaType;
    if (mt !== "video" && mt !== "audio") return;

    this._previewIdleRevokeToken = this._previewStreamToken;
    const delayMs = this._idleRevokePauseSeconds() * 1000;
    this._previewIdleRevokeTimer = setTimeout(() => {
      this._previewIdleRevokeTimer = null;
      this._handlePreviewIdleRevoke(this._previewIdleRevokeToken);
    }, delayMs);
  }

  _stopPreviewIdleRevokeTimer() {
    if (this._previewIdleRevokeTimer) {
      clearTimeout(this._previewIdleRevokeTimer);
      this._previewIdleRevokeTimer = null;
    }
    this._previewIdleRevokeToken = null;
  }

  async _handlePreviewIdleRevoke(token) {
    if (!token || token !== this._previewStreamToken) return;
    if (!this.previewOpen) return;
    const el = this._previewMediaEl;
    if (!el || !el.paused || el.ended) return;

    this._previewIdleResumeTime = Number.isFinite(el.currentTime) ? el.currentTime : null;

    try {
      this._previewRevokePromise = this._revokePreviewToken();
      await Promise.race([this._previewRevokePromise, new Promise((resolve) => setTimeout(resolve, 1500))]);
    } catch {
      // ignore
    }

    if (!this.previewOpen || token !== this._previewStreamToken) return;

    try {
      this._clearPreviewMediaSource();
    } catch {
      // ignore
    }

    this.previewIsPlaying = false;
    this.previewHasLoadedData = false;
    this.previewStreamUrl = null;
    this._previewStreamToken = null;
    this._previewSecurity = null;
    this._previewSourceAttached = false;
    this._previewIsHls = false;
    this.noticeMessage =
      this.noticeMessage ||
      "Playback was paused for a while, so the playback session was reset. Press Play to continue.";
  }

  _restorePreviewIdleResumeTime(el) {
    const resume = Number(this._previewIdleResumeTime);
    if (!Number.isFinite(resume) || resume <= 0 || !el) {
      this._previewIdleResumeTime = null;
      return;
    }

    try {
      const duration = Number(el.duration);
      if (!Number.isFinite(duration) || resume < Math.max(0, duration - 0.5)) {
        el.currentTime = resume;
      }
    } catch {
      // Native HLS may not be seekable immediately; ignore and continue playback.
    }

    this._previewIdleResumeTime = null;
  }

  async _sendPreviewHeartbeat() {
    if (!this.previewOpen) return;
    if (!this._previewStreamToken) return;

    const sec = this._previewSecurity || {};
    if (!sec.heartbeat_enabled) return;

    try {
      const el = this._previewMediaEl;
      await ajax("/media/heartbeat", {
        type: "POST",
        data: {
          token: this._previewStreamToken,
          current_time: Number.isFinite(el?.currentTime) ? el.currentTime : undefined,
          paused: !!el?.paused,
        },
      });
    } catch (e) {
      const status = e?.jqXHR?.status;

      if (status === 429) {
        // Session limit exceeded. Revoke this token and stop playback, but keep the overlay open.
        try {
          this._previewRevokePromise = this._revokePreviewToken();
          await this._previewRevokePromise;
        } catch {
          // ignore
        }

        try {
          this._previewMediaEl?.pause?.();
        } catch {
          // ignore
        }

        // Remove the stream source so the user can press Play again to request a new token.
        try {
          this._clearPreviewMediaSource();
        } catch {
          // ignore
        }

        this.previewIsPlaying = false;
        this.previewHasLoadedData = false;
        this.previewStreamUrl = null;
        this._previewStreamToken = null;

        this.noticeMessage =
          e?.jqXHR?.responseJSON?.errors?.join(", ") ||
          "Playback blocked: too many active sessions. Close another player and try again.";
      }
    }
  }

  _startPreviewHeartbeat() {
    if (this._previewHeartbeatTimer) return;
    if (!this.previewOpen) return;
    if (!this._previewStreamToken) return;

    const sec = this._previewSecurity || {};
    if (!sec.heartbeat_enabled) return;

    const intervalSec = Number(sec.heartbeat_interval_seconds);
    const intervalMs = Math.max(5000, (Number.isFinite(intervalSec) ? intervalSec : 15) * 1000);

    // First beat immediately, then interval.
    this._sendPreviewHeartbeat();
    this._previewHeartbeatTimer = setInterval(() => this._sendPreviewHeartbeat(), intervalMs);
  }

  _stopPreviewHeartbeat() {
    if (this._previewHeartbeatTimer) {
      clearInterval(this._previewHeartbeatTimer);
      this._previewHeartbeatTimer = null;
    }
  }

  async _revokePreviewToken() {
    const sec = this._previewSecurity || {};
    if (!sec.revoke_enabled) return;
    if (!this._previewStreamToken) return;

    try {
      await ajax("/media/revoke", {
        type: "POST",
        data: { token: this._previewStreamToken },
      });
    } catch {
      // ignore
    }
  }


  async fetchPreviewStreamUrl({ resetRetry, forceStream } = { resetRetry: false, forceStream: false }) {
    if (!this.previewItem?.public_id) return;

    const publicId = this.previewItem.public_id;

    if (resetRetry) this.previewRetryCount = 0;

    const query = new URLSearchParams();
    if (forceStream) {
      query.set("force_stream", "1");
    }
    const reuseCode = this.previewOverlay?.overlay_code;
    if (reuseCode) {
      query.set("overlay_code_reuse", reuseCode);
    }
    const qs = query.toString() ? `?${query.toString()}` : "";
    const res = await ajax(`/media/${publicId}/play${qs}`, { type: "GET" });

    // If the preview was closed/switched while awaiting the request, ignore the response.
    if (!this.previewOpen || this.previewItem?.public_id !== publicId) return;

    const url = res?.stream_url || null;
    const hlsUrl = res?.hls_master_url || null;
    const playbackUrl = hlsUrl || url;
    this.previewStreamUrl = playbackUrl;

    // Store security flags + extracted token for heartbeat/revocation.
    this._previewSecurity = res?.security || null;
    this._previewStreamToken = res?.token || this._extractTokenFromStreamUrl(playbackUrl);
    this._previewIsHls = !!hlsUrl;
    this._applyPreviewOverlay(res?.overlay || null);

    return playbackUrl;
  }

  _applyPreviewOverlay(overlay) {
    if (!overlay?.enabled || !overlay?.text) {
      this._stopPreviewOverlayRotation();
      this.previewOverlay = null;
      this.previewOverlayPositionIndex = 0;
      return;
    }

    this.previewOverlay = overlay;

    const positions = Array.isArray(overlay.positions) ? overlay.positions : [];
    if (positions.length > 0) {
      const code = String(overlay.overlay_code || overlay.text || "");
      let seed = 0;
      for (let i = 0; i < code.length; i++) {
        seed = (seed + code.charCodeAt(i)) % 2147483647;
      }
      this.previewOverlayPositionIndex = seed % positions.length;
    } else {
      this.previewOverlayPositionIndex = 0;
    }

    this._startPreviewOverlayRotation();
  }

  _startPreviewOverlayRotation() {
    this._stopPreviewOverlayRotation();
    if (!this.previewOverlayVisible) return;

    const positions = Array.isArray(this.previewOverlay?.positions) ? this.previewOverlay.positions : [];
    const intervalSec = Number(this.previewOverlay?.move_interval_seconds);
    if (positions.length < 2 || !Number.isFinite(intervalSec) || intervalSec <= 0) {
      return;
    }

    this._previewOverlayTimer = setInterval(() => {
      if (!this.previewOpen) return;
      const currentPositions = Array.isArray(this.previewOverlay?.positions) ? this.previewOverlay.positions : [];
      if (currentPositions.length < 2) return;
      this.previewOverlayPositionIndex = (Number(this.previewOverlayPositionIndex) + 1) % currentPositions.length;
    }, intervalSec * 1000);
  }

  _stopPreviewOverlayRotation() {
    if (this._previewOverlayTimer) {
      clearInterval(this._previewOverlayTimer);
      this._previewOverlayTimer = null;
    }
  }

  @action
  registerPreviewMedia(el) {
    if (!el) return;
    this._previewMediaEl = el;
    this._previewPlayerEl = el?.closest?.(".hb-media-preview__player") || null;

    // Ensure we have a sensible default aspect ratio before metadata is available.
    if (this.previewMediaType === "video" || this.previewMediaType === "audio") {
      const volume = this._normalizePreviewVolume(this.previewVolume, this._previewLastVolume || 1);
      try {
        el.volume = volume;
        el.muted = this.previewMuted || volume === 0;
        this.previewMuted = !!el.muted || volume === 0;
        this.previewVolume = volume;
      } catch {
        // Some mobile browsers do not allow script-controlled volume.
      }

      if (!Number.isFinite(this.previewAr) || this.previewAr === 1) {
        this._setPreviewAspect(16, 9);
      }
    }
  }

  @action
  async openPreview(item, evOrOptions = null) {
    if (!item?.public_id) return;
    if (item.playable === false) return;

    const options = evOrOptions && typeof evOrOptions === "object" && !evOrOptions.target ? evOrOptions : {};
    const requestedCommentId = Number(options.commentId) || null;
    const mt = this._normalizeMediaType(item.media_type || item.type || item.mediaType);

    this._setPreviewBodyClass(true);
    this.previewOpen = true;
    this.previewItem = item;
    this.previewStreamUrl = null;
    this._destroyPreviewHls();
    this._previewSourceAttached = false;
    this._previewIsHls = false;
    this._previewTriedStreamFallback = false;
    // Images need the URL immediately to display. For audio/video we defer token creation
    // until the user explicitly presses Play.
    this.previewLoading = mt === "image";
    this.previewStreamLoading = false;
    this.previewRetryCount = 0;
    this.previewAspect = null;
    this.previewAr = 1;
    this.previewPlayerMaxW = null;
    this.previewPanelMaxH = null;
    this.previewHasLoadedData = false;
    this.previewHasLoadedData = false;
    this.previewIsPlaying = false;
    this.previewCurrentTime = 0;
    this.previewDuration = 0;
    this.previewMuted = false;
    this.previewVolume = this._normalizePreviewVolume(this._previewLastVolume, 1);
    this.previewIsFullscreen = false;
    this.previewPseudoFullscreen = false;
    this.previewOverlay = null;
    this.previewOverlayPositionIndex = 0;
    this._resetPreviewComments();
    if (requestedCommentId) {
      this.previewTab = "comments";
      this.highlightedCommentId = requestedCommentId;
    }
    this._stopPreviewOverlayRotation();
    this._stopPreviewIdleRevokeTimer();
    this._previewIdleResumeTime = null;

    this._previewMediaEl = null;
    this._previewPlayerEl = null;
    this.errorMessage = null;

    // Provide a stable, best-effort ratio for audio/video so the layout doesn't jump.
    // For video we try to use any dimensions the backend may provide, otherwise we fall back
    // to 16:9 until the poster thumbnail loads.
    if (mt === "video") {
      const w =
        item.width ||
        item.video_width ||
        item.media_width ||
        item.thumbnail_width ||
        item.thumb_width ||
        item.thumb_w;
      const h =
        item.height ||
        item.video_height ||
        item.media_height ||
        item.thumbnail_height ||
        item.thumb_height ||
        item.thumb_h;

      if (Number.isFinite(Number(w)) && Number.isFinite(Number(h))) {
        this._setPreviewAspect(Number(w), Number(h));
      } else {
        this._setPreviewAspect(16, 9);
      }
    } else if (mt === "audio") {
      this._setPreviewAspect(16, 9);
    }

    this._schedulePreviewMeasure();

    if (mt === "image") {
      try {
        await this.fetchPreviewStreamUrl({ resetRetry: true });
      } catch (e) {
        this.errorMessage = e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Error";
      } finally {
        this.previewLoading = false;
        this._schedulePreviewMeasure();
      }
    } else {
      // For audio/video: show the player instantly, token will be requested on Play.
      this.previewLoading = false;
      this._schedulePreviewMeasure();
    }

    if (requestedCommentId && this.commentsConfig.enabled) {
      await this.loadComments({ reset: true, highlightId: requestedCommentId });
    }
  }

  @action
  closePreview() {
    try {
      this._previewMediaEl?.pause?.();
    } catch {
      // ignore
    }

    // Stop heartbeat/idle timers and revoke the current token (best-effort)
    this._stopPreviewHeartbeat();
    this._stopPreviewIdleRevokeTimer();
    this._previewRevokePromise = this._revokePreviewToken();
    this._previewSecurity = null;
    this._previewStreamToken = null;

    // Clear src to avoid leaving a stream URL in the DOM after closing.
    try {
      this._clearPreviewMediaSource();
    } catch {
      // ignore
    }

    try {
      const doc = document;
      const fsEl = this._getFullscreenElement();
      if (fsEl) {
        doc.exitFullscreen?.() ||
          doc.webkitExitFullscreen?.() ||
          doc.mozCancelFullScreen?.() ||
          doc.msExitFullscreen?.();
      }
    } catch {
      // ignore
    }

    this._clearMediaDeepLinkFromUrl();
    this.previewOpen = false;
    this._setPreviewBodyClass(false);
    this.previewItem = null;
    this.previewStreamUrl = null;
    this.previewLoading = false;
    this.previewStreamLoading = false;
    this.previewRetryCount = 0;
    this.previewAspect = null;
    this.previewAr = 1;
    this.previewPlayerMaxW = null;
    this.previewPanelMaxH = null;

    this.previewIsPlaying = false;
    this.previewCurrentTime = 0;
    this.previewDuration = 0;
    this.previewMuted = false;
    this.previewVolume = this._normalizePreviewVolume(this._previewLastVolume, 1);
    this.previewIsFullscreen = false;
    this.previewPseudoFullscreen = false;

    this._previewMediaEl = null;
    this._previewPlayerEl = null;
    this.previewOverlay = null;
    this.previewOverlayPositionIndex = 0;
    this._resetPreviewComments();
    this._stopPreviewOverlayRotation();
    this._stopPreviewIdleRevokeTimer();
    this._previewIdleResumeTime = null;

    if (this._previewMeasureRaf) {
      cancelAnimationFrame(this._previewMeasureRaf);
      this._previewMeasureRaf = null;
    }
  }

  @action
  stopBackdropClick(e) {
    e?.stopPropagation?.();
  }

  @action
  async onPlayerError() {
    if (!this.previewOpen || !this.previewItem?.public_id) return;

    // If we haven't requested a token yet (audio/video before first play), ignore.
    if (!this.previewStreamUrl) return;

    // Refreshing the token: pause heartbeats while we rotate the stream URL.
    this._stopPreviewHeartbeat();

    if (this.previewRetryCount >= 3) return;
    this.previewRetryCount += 1;

    try {
      await this.fetchPreviewStreamUrl({ resetRetry: false });

      // The template no longer binds `src` for audio/video (to avoid loading
      // anything until the user explicitly presses Play), so we must re-attach
      // the refreshed stream URL directly to the element.
      const el = this._previewMediaEl;
      if (el && this.previewStreamUrl) {
        try {
          // Replace the previous source completely to ensure new token is used.
          this._clearPreviewMediaSource();

          if (this._isHlsUrl(this.previewStreamUrl)) {
            const sourceUrl = this.previewStreamUrl;
            await this._attachHlsToPreview(sourceUrl);
            if (!this.previewOpen || this._previewMediaEl !== el || this.previewStreamUrl !== sourceUrl) return;
          } else {
            el.src = this.previewStreamUrl;
            this._previewSourceAttached = true;
            el.load?.();
          }
          if (this.previewIsPlaying) {
            const p = el.play?.();
            if (p && typeof p.catch === "function") p.catch(() => {});
          }
          if (this.previewIsPlaying) {
            this._startPreviewHeartbeat();
          }
        } catch {
          // ignore
        }
      }
    } catch {
      // ignore
    }
  }

  @action
  async retryProcessing(item, ev) {
    ev?.stopPropagation?.();
    if (!item?.public_id) return;

    try {
      await ajax(`/media/${item.public_id}/retry`, { type: "POST" });
      this.noticeMessage = I18n.t("media_gallery.retry_queued");
      await this.refresh();
    } catch (e) {
      this.errorMessage = e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Error";
    }
  }

  // -----------------------
  // Data load
  // -----------------------
  async refresh({ silent } = { silent: false }) {
    if (!silent) {
      this.loading = true;
    }
    this.errorMessage = null;

    if (this.viewAccessDenied) {
      this.items = [];
      this.total = 0;
      if (!silent) {
        this.loading = false;
      }
      return;
    }
    // Notice messages (e.g. upload/delete/retry) are cleared explicitly by user
    // actions (Search/Reset/Tab/Paging) so silent polling doesn't wipe them.

    try {
      const data = {
        page: this.page,
        per_page: this.perPage,
      };

      const tags = uniqStrings(this.tagsSelected || []);
      const q = this.activeSearchQuery;
      if (q) data.q = q;
      const uploader = this.normalizedUploaderFilter;
      if (uploader) data.uploader = uploader;
      if (this.mediaType) data.media_type = this.mediaType;
      if (this.gender) data.gender = this.gender;
      data.sort = this.normalizedSortBy;

      const endpoint = this.isMine ? "/media/my" : "/media";
      if (this.isMine && this.status) data.status = this.status;

      const res = await this._fetchWithTagFallback(endpoint, data, tags);

      let media = res?.media_items || [];
      const total = res?.total ?? media.length;

      // Ensure consistent filtering behavior across tabs/endpoints
      media = this._applyClientFilters(media);

      // Normalize per-item media type once (used throughout templates).
      media = (media || []).map((m) => this._decorateItem(m));

      // Apply thumb failure state that survives refresh()
      this._applyThumbFailureState(media);

      this.items = media;
      this.page = res?.page || this.page;
      this.perPage = res?.per_page || this.perPage;
      this.total = total;

      // Thumbnails are rendered directly from `thumbnail_url`.

      if (!this._pendingOpenPublicId) {
        this._handleUrlMediaDeepLink();
      }
      await this._openPendingMediaDeepLink();

      this.schedulePollingIfNeeded();
    } catch (e) {
      const status = e?.jqXHR?.status;
      if (status === 403 || status === 404) {
        this.errorMessage = I18n.t("media_gallery.errors.not_available");
      } else {
        this.errorMessage = e?.jqXHR?.responseJSON?.errors?.join(", ") || e?.message || "Error";
      }
    } finally {
      if (!silent) {
        this.loading = false;
      }
    }
  }

  <template>
  <section class="hb-media-library-page" {{didUpdate this.onRouteUploaderChange @routeUploader}}>
    <div class="hb-media-library-header">
      <h1>{{i18n "media_gallery.title"}}</h1>

      {{#if this.canViewMedia}}
        <div class="hb-media-library-tabs">
          <button
            class={{concat "btn " (if (eq this.activeTab "all") "btn-primary" "btn-default")}}
            type="button"
            {{on "click" (fn this.switchTab "all")}}
          >
            {{i18n "media_gallery.all"}}
          </button>

          <button
            class={{concat "btn " (if (eq this.activeTab "mine") "btn-primary" "btn-default")}}
            type="button"
            {{on "click" (fn this.switchTab "mine")}}
          >
            {{i18n "media_gallery.mine"}}
          </button>
        </div>
      {{/if}}

      <div>
        <button
          class="btn btn-primary"
          type="button"
          disabled={{not this.canUploadMedia}}
          title={{this.uploadButtonTitle}}
          {{on "click" this.toggleUpload}}
        >
          {{#if this.showUpload}}
            {{i18n "media_gallery.close"}}
          {{else}}
            {{i18n "media_gallery.upload"}}
          {{/if}}
        </button>
      </div>
    </div>

    {{#if this.noticeMessage}}
      <div class="alert alert-info">{{this.noticeMessage}}</div>
    {{/if}}

    {{#if this.errorMessage}}
      <div class="alert alert-error">{{this.errorMessage}}</div>
    {{/if}}


    {{#if this.showMediaLibraryNotice}}
      <div class="alert alert-info hb-media-library-guidelines-notice">
        {{#if this.mediaLibraryNoticeTitle}}
          <strong>{{this.mediaLibraryNoticeTitle}}</strong>
        {{/if}}

        {{#if this.mediaLibraryNoticeBody}}
          <div>
            {{this.mediaLibraryNoticeBodyParts.before}}
            {{#if this.mediaLibraryNoticeBodyParts.inline}}
              <a
                class="hb-media-library-guidelines-link"
                href={{this.uploadTermsUrl}}
                target="_blank"
                rel="noopener noreferrer"
              >{{this.mediaLibraryNoticeBodyParts.linkText}}</a>{{this.mediaLibraryNoticeBodyParts.after}}
            {{else}}
              <a
                class="hb-media-library-guidelines-link"
                href={{this.uploadTermsUrl}}
                target="_blank"
                rel="noopener noreferrer"
              >{{this.mediaLibraryNoticeFallbackLinkText}}</a>
            {{/if}}
          </div>
        {{/if}}
      </div>
    {{/if}}

    {{#if this.viewAccessDenied}}
      <div class="alert alert-info hb-media-library-access-message">
        <strong>{{this.viewAccessHeading}}</strong>
        <div>{{this.viewAccessMessage}}</div>
      </div>
    {{/if}}

    {{#if this.uploadAccessDenied}}
      <div class="alert alert-info hb-media-library-access-message">
        <strong>{{this.uploadAccessHeading}}</strong>
        <div>{{this.uploadAccessMessage}}</div>
      </div>
    {{/if}}

    {{#if (and this.showUpload this.canUploadMedia)}}
      <div class="hb-media-library-panel">
        <div class="hb-media-library-panel-title">Upload</div>

        <div class="hb-media-library-form-grid">
          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.pick_file"}}</label>
            <div class="hb-file-picker">
              <input
                id="hb-media-upload-file"
                class="hb-file-picker__input"
                type="file"
                accept="image/*,video/*,audio/*"
                {{on "change" this.onPickFile}}
              />

              <label class="btn btn-default hb-file-picker__btn" for="hb-media-upload-file">
                Select file…
              </label>

              {{#if this.uploadFile}}
                <span class="hb-file-picker__filename" title={{this.uploadFile.name}}>
                  {{this.uploadFile.name}}
                </span>
              {{else}}
                <span class="hb-file-picker__placeholder">No file selected</span>
              {{/if}}
            </div>
          </div>

          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.title_label"}}</label>
            <input
              type="text"
              value={{this.uploadTitle}}
              placeholder={{i18n "media_gallery.title_placeholder"}}
              maxlength="200"
              {{on "input" this.setUploadTitle}}
            />
          </div>

          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.description_label"}}</label>
            <textarea rows="5" maxlength="4000" value={{this.uploadDescription}} {{on "input" this.setUploadDescription}}></textarea>
          </div>

          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.tags_plain_label"}}</label>

            <div class="hb-multi-select" data-hb-ms="upload">
              <div class="hb-multi-select__control">
                <div class="hb-multi-select__pills">
                  {{#each this.uploadTagsSelected as |t|}}
                    <span class="hb-multi-select__pill">
                      <span class="hb-multi-select__pill-text">{{t}}</span>
                      <button type="button" class="hb-multi-select__remove" {{on "click" (fn this.removeUploadTag t)}}>
                        ×
                      </button>
                    </span>
                  {{/each}}

                  <input
                    class="hb-multi-select__input"
                    type="text"
                    placeholder={{i18n "media_gallery.tag_search_placeholder"}}
                    value={{this.uploadTagsQuery}}
                    maxlength="40"
                    {{on "focus" this.openUploadTags}}
                    {{on "input" this.onUploadTagsQuery}}
                    {{on "keydown" this.onUploadTagsKeydown}}
                  />
                </div>

                <button type="button" class="hb-multi-select__toggle" {{on "click" this.openUploadTags}} aria-label={{i18n "media_gallery.tag_toggle_aria"}}>
                  +
                </button>
              </div>

              {{#if this.uploadTagsOpen}}
                <div class="hb-multi-select__menu">
                  {{#if (gt this.uploadTagSuggestions.length 0)}}
                    {{#each this.uploadTagSuggestions as |opt|}}
                      <div class="hb-multi-select__option" {{on "mousedown" (fn this.addUploadTag opt)}}>
                        {{opt}}
                      </div>
                    {{/each}}
                  {{else}}
                    <div class="hb-multi-select__empty">{{i18n "media_gallery.tag_no_matches"}}</div>
                  {{/if}}
                </div>
              {{/if}}
            </div>
          </div>

          {{#if this.watermarkUiVisible}}
            <div class="hb-field hb-field--span2">
              <label class="form-label">{{i18n "media_gallery.watermark.label"}}</label>

              <div class="hb-watermark-row">
                {{#if this.watermarkCanToggle}}
                  <label class="hb-checkbox hb-watermark-toggle">
                    <input
                      type="checkbox"
                      checked={{this.uploadWatermarkEnabled}}
                      disabled={{this.watermarkUiDisabled}}
                      {{on "change" this.toggleUploadWatermark}}
                    />
                    <span>{{i18n "media_gallery.watermark.apply"}}</span>
                  </label>
                {{/if}}

                {{#if this.watermarkCanChoosePreset}}
                  <div class="hb-watermark-preset">
                    <span class="hb-watermark-preset__label">{{i18n "media_gallery.watermark.preset"}}</span>
                    <select
                      value={{this.uploadWatermarkPresetId}}
                      disabled={{or this.watermarkUiDisabled (and this.watermarkCanToggle (not this.uploadWatermarkEnabled))}}
                      {{on "change" this.setUploadWatermarkPreset}}
                    >
                      <option value="">
                        {{i18n "media_gallery.watermark.preset_default"}}
                        {{#if this.watermarkDefaultLabel}}
                          ({{this.watermarkDefaultLabel}})
                        {{/if}}
                      </option>
                      {{#each this.watermarkPresets as |p|}}
                        <option value={{p.id}}>{{p.label}}</option>
                      {{/each}}
                    </select>
                  </div>
                {{/if}}
              </div>

              {{#if this.watermarkUiDisabled}}
                <div class="hb-muted">Watermark applies to video and image uploads only.</div>
              {{/if}}
            </div>
          {{/if}}

          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.gender_label"}}</label>
            <select {{on "change" this.setUploadGender}} value={{this.uploadGender}}>
              <option value="">{{i18n "media_gallery.genders.select_placeholder"}}</option>
              <option value="male">{{i18n "media_gallery.genders.male"}}</option>
              <option value="female">{{i18n "media_gallery.genders.female"}}</option>
              <option value="both">{{i18n "media_gallery.genders.both"}}</option>
              <option value="non_binary">{{i18n "media_gallery.genders.non_binary"}}</option>
              <option value="objects">{{i18n "media_gallery.genders.objects"}}</option>
              <option value="other">{{i18n "media_gallery.genders.other"}}</option>
            </select>
          </div>

          <div class="hb-field hb-field--span2">
            <label class="form-label">{{i18n "media_gallery.authorization.label"}}</label>

            <label class="hb-checkbox hb-authorization-checkbox">
              <input
                type="checkbox"
                checked={{this.uploadAuthorized}}
                disabled={{this.uploadBusy}}
                {{on "change" this.setUploadAuthorized}}
              />
              <span class="hb-authorization-text">
                {{#if this.uploadTermsUrl}}
                  {{i18n "media_gallery.authorization.text_with_terms_prefix"}}
                  <a
                    class="hb-authorization-link"
                    href={{this.uploadTermsUrl}}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    {{i18n "media_gallery.authorization.link"}}
                  </a>{{i18n "media_gallery.authorization.text_with_terms_suffix"}}
                {{else}}
                  {{i18n "media_gallery.authorization.text_no_terms"}}
                {{/if}}
              </span>
            </label>
          </div>
        </div>

        {{#if this.uploadProgressVisible}}
          <div class="hb-media-upload-progress" role="status" aria-live="polite">
            <div class="hb-media-upload-progress__label">
              <span>{{this.uploadProgressText}}</span>
              <span>{{this.uploadProgressPercent}}%</span>
            </div>
            <div class="hb-media-upload-progress__bar" aria-hidden="true">
              <div class="hb-media-upload-progress__fill" style={{this.uploadProgressStyle}}></div>
            </div>
          </div>
        {{/if}}

        <div class="hb-media-library-actions-row">
          <button
            class="btn btn-primary"
            type="button"
            disabled={{this.uploadSubmitDisabled}}
            {{on "click" this.submitUpload}}
          >
            {{#if this.uploadBusy}}
              {{i18n "media_gallery.uploading"}}
            {{else}}
              Start upload
            {{/if}}
          </button>

          {{#if this.canCancelChunkedUpload}}
            <button
              class="btn btn-default"
              type="button"
              {{on "click" this.cancelChunkedUpload}}
            >
              Cancel upload
            </button>
          {{/if}}

          <button
            class="btn btn-default"
            type="button"
            disabled={{this.uploadBusy}}
            {{on "click" this.resetUploadForm}}
          >
            Reset form
          </button>
        </div>
      </div>
    {{/if}}

    {{#if this.canViewMedia}}
    <div class="hb-media-library-panel">
      <div class="hb-media-library-panel-title">Filters</div>

      <div class="hb-media-library-form-grid">
        <div class="hb-field hb-field--span2">
          <label class="form-label">{{i18n "media_gallery.search_placeholder"}}</label>
          <input type="text" maxlength="200" value={{this.q}} {{on "input" this.setQ}} />
        </div>

        <div class="hb-field hb-field--span2 hb-uploader-filter" data-hb-ms="uploader">
          <label class="form-label">{{i18n "media_gallery.uploader_filter_label"}}</label>
          <input
            type="text"
            maxlength="60"
            value={{this.uploader}}
            placeholder={{i18n "media_gallery.uploader_filter_placeholder"}}
            autocomplete="off"
            {{on "focus" this.openUploaderSuggestions}}
            {{on "input" this.setUploader}}
            {{on "keydown" this.onUploaderKeydown}}
          />

          {{#if this.uploaderSuggestionsOpen}}
            <div class="hb-uploader-filter__menu">
              {{#if this.uploaderAutocompleteReady}}
                {{#if this.uploaderSuggestionsLoading}}
                  <div class="hb-uploader-filter__empty">{{i18n "media_gallery.uploader_filter_loading"}}</div>
                {{else if (gt this.uploaderSuggestions.length 0)}}
                  {{#each this.uploaderSuggestions as |user|}}
                    <button
                      type="button"
                      class="hb-uploader-filter__option"
                      {{on "mousedown" (fn this.selectUploaderSuggestion user)}}
                    >
                      <span class="hb-uploader-filter__username">{{this.cleanUsername user.username}}</span>
                    </button>
                  {{/each}}
                {{else}}
                  <div class="hb-uploader-filter__empty">{{i18n "media_gallery.uploader_filter_no_matches"}}</div>
                {{/if}}
              {{else}}
                <div class="hb-uploader-filter__empty">{{i18n "media_gallery.uploader_filter_min_chars"}}</div>
              {{/if}}
            </div>
          {{/if}}
        </div>

        <div class="hb-field">
          <label class="form-label">{{i18n "media_gallery.type_label"}}</label>
          <select {{didInsert this.syncMediaTypeSelect}} {{on "change" this.setMediaType}} value={{this.mediaType}}>
            <option value="" selected={{eq this.mediaType ""}}>Do not consider</option>
            <option value="image" selected={{eq this.mediaType "image"}}>image</option>
            <option value="video" selected={{eq this.mediaType "video"}}>video</option>
            <option value="audio" selected={{eq this.mediaType "audio"}}>audio</option>
          </select>
        </div>

        <div class="hb-field">
          <label class="form-label">{{i18n "media_gallery.gender_label"}}</label>
          <select {{didInsert this.syncGenderSelect}} {{on "change" this.setGender}} value={{this.gender}}>
            <option value="" selected={{eq this.gender ""}}>Do not consider</option>
            <option value="male" selected={{eq this.gender "male"}}>{{i18n "media_gallery.genders.male"}}</option>
            <option value="female" selected={{eq this.gender "female"}}>{{i18n "media_gallery.genders.female"}}</option>
            <option value="both" selected={{eq this.gender "both"}}>{{i18n "media_gallery.genders.both"}}</option>
            <option value="non_binary" selected={{eq this.gender "non_binary"}}>{{i18n "media_gallery.genders.non_binary"}}</option>
            <option value="objects" selected={{eq this.gender "objects"}}>{{i18n "media_gallery.genders.objects"}}</option>
            <option value="other" selected={{eq this.gender "other"}}>{{i18n "media_gallery.genders.other"}}</option>
          </select>
        </div>

        <div class="hb-field hb-field--span2">
          <label class="form-label">{{i18n "media_gallery.tags_plain_label"}}</label>

          <div class="hb-multi-select" data-hb-ms="filter">
            <div class="hb-multi-select__control">
              <div class="hb-multi-select__pills">
                {{#each this.tagsSelected as |t|}}
                  <span class="hb-multi-select__pill">
                    <span class="hb-multi-select__pill-text">{{t}}</span>
                    <button type="button" class="hb-multi-select__remove" {{on "click" (fn this.removeFilterTag t)}}>
                      ×
                    </button>
                  </span>
                {{/each}}

                <input
                  class="hb-multi-select__input"
                  type="text"
                  placeholder={{i18n "media_gallery.tag_search_placeholder"}}
                  value={{this.filterTagsQuery}}
                  {{on "focus" this.openFilterTags}}
                  {{on "input" this.onFilterTagsQuery}}
                  {{on "keydown" this.onFilterTagsKeydown}}
                />
              </div>

              <button type="button" class="hb-multi-select__toggle" {{on "click" this.openFilterTags}} aria-label={{i18n "media_gallery.tag_toggle_aria"}}>
                +
              </button>
            </div>

            {{#if this.filterTagsOpen}}
              <div class="hb-multi-select__menu">
                {{#if (gt this.filterTagSuggestions.length 0)}}
                  {{#each this.filterTagSuggestions as |opt|}}
                    <div class="hb-multi-select__option" {{on "mousedown" (fn this.addFilterTag opt)}}>
                      {{opt}}
                    </div>
                  {{/each}}
                {{else}}
                  <div class="hb-multi-select__empty">{{i18n "media_gallery.tag_no_matches"}}</div>
                {{/if}}
              </div>
            {{/if}}
          </div>
        </div>

        {{#if this.isMine}}
          <div class="hb-field">
            <label class="form-label">{{i18n "media_gallery.status_label"}}</label>
            <select {{on "change" this.setStatus}} value={{this.status}}>
              <option value="" selected={{eq this.status ""}}>Do not consider</option>
              <option value="queued" selected={{eq this.status "queued"}}>{{i18n "media_gallery.status_queued"}}</option>
              <option value="processing" selected={{eq this.status "processing"}}>{{i18n "media_gallery.status_processing"}}</option>
              <option value="ready" selected={{eq this.status "ready"}}>{{i18n "media_gallery.status_ready"}}</option>
              <option value="failed" selected={{eq this.status "failed"}}>{{i18n "media_gallery.status_failed"}}</option>
            </select>
          </div>
        {{/if}}

        <div class="hb-field">
          <label class="form-label">Sort by</label>
          <select {{on "change" this.setSortBy}} value={{this.sortBy}}>
            <option value="newest" selected={{eq this.normalizedSortBy "newest"}}>Newest first</option>
            <option value="oldest" selected={{eq this.normalizedSortBy "oldest"}}>Oldest first</option>
            <option value="title_asc" selected={{eq this.normalizedSortBy "title_asc"}}>Title A-Z</option>
            <option value="title_desc" selected={{eq this.normalizedSortBy "title_desc"}}>Title Z-A</option>
            <option value="most_liked" selected={{eq this.normalizedSortBy "most_liked"}}>Most liked</option>
            <option value="most_viewed" selected={{eq this.normalizedSortBy "most_viewed"}}>Most viewed</option>
            <option value="most_commented" selected={{eq this.normalizedSortBy "most_commented"}}>Most commented</option>
          </select>
        </div>

        <div class="hb-field">
          <label class="form-label">{{i18n "media_gallery.per_page_label"}}</label>
          <select {{on "change" this.setPerPage}} value={{this.perPage}}>
            <option value="20" selected={{eq this.perPage 20}}>20</option>
            <option value="30" selected={{eq this.perPage 30}}>30</option>
            <option value="40" selected={{eq this.perPage 40}}>40</option>
          </select>
        </div>
      </div>

      <div class="hb-media-library-actions-row">
        <button class="btn btn-primary" type="button" {{on "click" this.applyFilters}}>
          Search
        </button>

        <button class="btn btn-default" type="button" {{on "click" this.clearFilters}}>
          Reset filters
        </button>
      </div>
    </div>

    {{#if this.loading}}
      <p>{{i18n "loading"}}</p>
    {{else}}
      {{#if (gt this.items.length 0)}}
        <div class="hb-media-library-list">
          {{#each this.items key="public_id" as |item|}}
            <article class="hb-media-library-row">
              <button
                class="hb-media-library-row__thumbBtn"
                type="button"
                aria-label={{item.title}}
                {{on "click" (fn this.openPreview item)}}
              >
                <div class="hb-media-library-row__thumb {{if (or (not item._hb_display_ready) item._thumbFailed (not item.thumbnail_url)) "hb-media-library-row__thumb--placeholder"}} {{if item._hb_blur_thumb "hb-media-library-row__thumb--blurred"}}">
                  {{#if (and (eq item._hb_media_type "audio") this.audioPlaceholderUrl item._hb_display_ready)}}
                    <img alt="" src={{this.audioPlaceholderUrl}} loading="lazy" decoding="async" />
                  {{else if (and item._hb_display_ready item.thumbnail_url (not item._thumbFailed))}}
                    <img
                      alt=""
                      src={{item.thumbnail_url}}
                      data-thumb-base={{item.thumbnail_url}}
                      loading="lazy"
                      decoding="async"
                      {{on "load" (fn this.onThumbLoad item)}}
                      {{on "error" (fn this.onThumbError item)}}
                    />
                  {{else}}
                    <span class="hb-media-library-row__thumbLoading">
                      {{#if (eq item._hb_media_type "audio")}}
                        <span class="hb-media-library-audio-thumb">
                          {{#if this.audioPlaceholderUrl}}
                            <img
                              class="hb-media-library-audio-thumb__img"
                              alt=""
                              src={{this.audioPlaceholderUrl}}
                              loading="lazy"
                              decoding="async"
                            />
                          {{else}}
                            {{icon "music"}}
                            <span class="hb-media-library-audio-thumb__text">Audio</span>
                          {{/if}}
                        </span>
                      {{else}}
                        {{#if item._thumbFailed}}
                          No thumbnail
                        {{else if item.status}}
                          {{item.status}}
                        {{else}}
                          Loading
                        {{/if}}
                      {{/if}}
                    </span>
                  {{/if}}

                  {{#if (and item._hb_blur_thumb item._hb_display_ready item.thumbnail_url (not item._thumbFailed))}}
                    <div class="hb-media-library-row__sensitiveOverlay" aria-hidden="true">
                      <span class="hb-media-library-row__sensitiveBadge">
                        <span class="hb-media-library-row__sensitiveIcon">{{icon "eye"}}</span>
                        <span>{{i18n "media_gallery.blurred_thumbnail"}}</span>
                      </span>
                    </div>
                  {{/if}}

                  <div class="hb-media-library-row__thumbOverlay" aria-hidden="true">
                    <span class="hb-media-library-row__typeBadge">{{or item._hb_media_type item.media_type}}</span>
                    {{#if item.duration_seconds}}
                      <span class="hb-media-library-row__duration">{{this.formatDuration item.duration_seconds}}</span>
                    {{/if}}
                  </div>
                </div>
              </button>

              <div class={{concat "hb-media-library-row__content" (if this.isMine " hb-media-library-row__content--mine" "")}}>
                <div class="hb-media-library-row__headline">
                  <button
                    class="hb-media-library-row__title"
                    type="button"
                    {{on "click" (fn this.openPreview item)}}
                  >
                    {{item.title}}
                  </button>

                  <div class={{concat "hb-media-library-row__actions" (if this.isMine " hb-media-library-row__actions--mine" "")}}>
                    {{#if this.isMine}}
                      <div class="right-actions right-actions--stacked">
                        <button
                          class="btn btn-small btn-default"
                          type="button"
                          {{on "click" (fn this.openEditModal item)}}
                        >
                          {{i18n "media_gallery.edit"}}
                        </button>

                        <button
                          class="btn btn-small btn-danger"
                          type="button"
                          disabled={{or (eq item.status "queued") (eq item.status "processing")}}
                          title={{if (or (eq item.status "queued") (eq item.status "processing")) (i18n "media_gallery.delete_processing_notice") ""}}
                          {{on "click" (fn this.openDeleteConfirm item)}}
                        >
                          Delete
                        </button>

                        {{#if (eq item.status "failed")}}
                          <button class="btn btn-small btn-danger" type="button" {{on "click" (fn this.retryProcessing item)}}>
                            {{i18n "media_gallery.retry"}}
                          </button>
                        {{/if}}
                      </div>
                    {{else}}
                      <div class="hb-media-likeCluster">
                        <button
                          class={{concat "hb-media-like " (if item.liked "is-liked " "") (if item._likePending "is-pending" "")}}
                          type="button"
                          disabled={{item._likePending}}
                          aria-label={{if item.liked "Unlike" "Like"}}
                          {{on "click" (fn this.toggleLike item)}}
                        >
                          <span class="hb-media-like__count">{{item.likes_count}}</span>
                          {{icon (if item.liked "heart" "far-heart")}}
                        </button>
                        {{#if (this.canOpenLikeDetails item)}}
                          <button
                            class="hb-media-likeDetailsBtn"
                            type="button"
                            title={{i18n "media_gallery.like_details_title"}}
                            aria-label={{i18n "media_gallery.like_details_title"}}
                            {{on "click" (fn this.openLikeDetails item)}}
                          >
                            {{icon "users"}}
                            <span>{{i18n "media_gallery.like_details_short"}}</span>
                          </button>
                        {{/if}}
                      </div>
                    {{/if}}
                  </div>
                </div>

                <div class="hb-media-library-row__meta">
                  {{#if item.uploader_username}}
                    <span class="hb-media-library-row__metaLabel">Uploaded by:</span>
                    <a
                      class="hb-media-library-row__uploader trigger-user-card"
                      href={{concat "/u/" (this.cleanUsername item.uploader_username)}}
                      data-user-card={{this.cleanUsername item.uploader_username}}
                      title={{this.cleanUsername item.uploader_username}}
                      {{on "click" (fn this.handleUploaderUserClick item.uploader_username)}}
                    >
                      {{this.cleanUsername item.uploader_username}}
                    </a>
                    <span class="hb-media-library-row__sep">·</span>
                  {{/if}}

                  <span class="hb-media-library-row__metaLabel">Type:</span>
                  <span class="hb-media-library-row__metaItem">{{this.prettyMediaType item.media_type}}</span>

                  {{#if item.created_at}}
                    <span class="hb-media-library-row__sep">·</span>
                    <span class="hb-media-library-row__metaLabel">Uploaded on:</span>
                    <span class="hb-media-library-row__metaItem">{{this.formatCreatedAt item.created_at}}</span>
                  {{/if}}

                  <span class="hb-media-library-row__sep">·</span>
                  <span class="hb-media-library-row__metaItem">{{item.views_count}} {{i18n "media_gallery.views"}}</span>

                  {{#if this.commentsConfig.enabled}}
                    <span class="hb-media-library-row__sep">·</span>
                    <span class="hb-media-library-row__metaItem">{{or item.comments_count 0}} {{i18n "media_gallery.comments_count"}}</span>
                  {{/if}}
                </div>

                {{#if item.description}}
                  <div class="hb-media-library-row__description" title={{item.description}}>
                    {{item.description}}
                  </div>
                {{/if}}

                {{#if (or item.gender item.tags (and this.isMine item.status) this.isMine)}}
                  <div class="hb-media-library-row__footer">
                    <div class="hb-media-library-row__footerBadges">
                      {{#if (and this.isMine item.status)}}
                        <span
                          class={{concat
                            "hb-media-library-badge "
                            (if (eq item.status "ready") "hb-media-library-badge--ok" (if (eq item.status "failed") "hb-media-library-badge--warn" ""))
                          }}
                        >
                          {{item.status}}
                        </span>
                      {{/if}}

                      {{#if item.gender}}
                        <span class="hb-media-library-badge">{{this.prettyGender item.gender}}</span>
                      {{/if}}

                      {{#if item.tags}}
                        {{#each item.tags as |t|}}
                          <span class="hb-media-library-badge">{{t}}</span>
                        {{/each}}
                      {{/if}}
                    </div>

                    {{#if this.isMine}}
                      <div class={{concat "hb-media-library-row__footerActions" (if this.isMine " hb-media-library-row__footerActions--mine" "")}}>
                        <div class="hb-media-likeCluster">
                          <button
                            class={{concat "hb-media-like " (if item.liked "is-liked " "") (if item._likePending "is-pending" "")}}
                            type="button"
                            disabled={{item._likePending}}
                            aria-label={{if item.liked "Unlike" "Like"}}
                            {{on "click" (fn this.toggleLike item)}}
                          >
                            <span class="hb-media-like__count">{{item.likes_count}}</span>
                            {{icon (if item.liked "heart" "far-heart")}}
                          </button>
                          {{#if (this.canOpenLikeDetails item)}}
                            <button
                              class="hb-media-likeDetailsBtn"
                              type="button"
                              title={{i18n "media_gallery.like_details_title"}}
                              aria-label={{i18n "media_gallery.like_details_title"}}
                              {{on "click" (fn this.openLikeDetails item)}}
                            >
                              {{icon "users"}}
                              <span>{{i18n "media_gallery.like_details_short"}}</span>
                            </button>
                          {{/if}}
                        </div>
                      </div>
                    {{/if}}
                  </div>
                {{/if}}
              </div>
            </article>
          {{/each}}
        </div>

        <div class="hb-media-library-pagination">
          <button class="btn btn-default" type="button" disabled={{not this.hasPrev}} {{on "click" this.goPrev}}>‹</button>
          <div>{{this.page}} / {{this.totalPages}} · {{this.total}} {{i18n "media_gallery.total"}}</div>
          <button class="btn btn-default" type="button" disabled={{not this.hasNext}} {{on "click" this.goNext}}>›</button>
        </div>
      {{else}}
        <p class="hb-media-library-empty-state">{{this.emptyResultsMessage}}</p>
      {{/if}}
    {{/if}}
    {{/if}}

    {{!-- Preview modal --}}
    {{#if this.previewOpen}}
      <div
        class="hb-media-library-modal-backdrop"
        role="dialog"
        aria-modal="true"
        {{on "click" this.closePreview}}
        {{on "contextmenu" this.blockContextMenu}}
        {{on "mousedown" this.blockRightMouseDown}}
      >
        <div
          class="hb-media-library-modal"
          {{on "click" this.stopBackdropClick}}
          {{on "contextmenu" this.blockContextMenu}}
          {{on "mousedown" this.blockRightMouseDown}}
        >
          <button class="btn btn-icon hb-media-preview__close" type="button" {{on "click" this.closePreview}}>
            <svg class="hb-media-preview__closeIcon" viewBox="0 0 24 24" width="14" height="14" aria-hidden="true" focusable="false"><path fill="currentColor" d="M18.3 5.71a1 1 0 0 0-1.41 0L12 10.59 7.11 5.7A1 1 0 0 0 5.7 7.11L10.59 12l-4.9 4.89a1 1 0 1 0 1.42 1.42L12 13.41l4.89 4.9a1 1 0 0 0 1.42-1.42L13.41 12l4.9-4.89a1 1 0 0 0-.01-1.4z"/></svg>
            <span class="sr-only">{{i18n "media_gallery.close"}}</span>
          </button>

  <div class="hb-media-library-modal-body hb-media-library-modal-body--preview">
            {{#if this.previewLoading}}
              <p>{{i18n "loading"}}</p>
            {{else}}
              <div class="hb-media-preview">
                <div class={{concat "hb-media-preview__media " (if (or (eq this.previewMediaType "video") (eq this.previewMediaType "audio")) "has-controls" "")}}>
                  <div class={{concat "hb-media-preview__player " this.previewAspectClass (if this.previewPseudoFullscreen " is-pseudo-fullscreen" "")}} style={{this.previewPlayerStyle}}>
                    {{#if (eq this.previewItem.media_type "image")}}
                      <div class="hb-media-preview__imageWrap">
                        <img alt="" src={{this.previewStreamUrl}} {{on "load" this.onPreviewImageLoad}} {{on "dblclick" this.toggleImageFullscreen}} />

                        {{#if this.previewOverlayVisible}}
                          <div class={{concat "hb-media-playback-overlay " this.previewOverlayPositionClass}} style={{this.previewOverlayStyle}} aria-hidden="true">
                            {{this.previewOverlayText}}
                          </div>
                        {{/if}}

                        <button
                          class="hb-media-preview__imgFsBtn"
                          type="button"
                          aria-label={{if this.previewFullscreenActive "Exit fullscreen" "Fullscreen"}}
                          {{on "click" this.toggleImageFullscreen}}
                        >
                          {{#if this.previewFullscreenActive}}
                            <svg class="hb-media-preview__imgFsIcon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                              <path
                                fill="currentColor"
                                d="M9 3H5a2 2 0 0 0-2 2v4h2V5h4V3zm12 0h-4v2h4v4h2V5a2 2 0 0 0-2-2zM5 19v-4H3v4a2 2 0 0 0 2 2h4v-2H5zm16-4v4h-4v2h4a2 2 0 0 0 2-2v-4h-2z"
                              ></path>
                              <path
                                fill="currentColor"
                                d="M9 9h2V7H7v4h2V9zm8 0v2h2V7h-4v2h2zm-8 8v-2H7v4h4v-2H9zm8 0h-2v2h4v-4h-2v2z"
                              ></path>
                            </svg>
                          {{else}}
                            <svg class="hb-media-preview__imgFsIcon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                              <path
                                fill="currentColor"
                                d="M9 3H5a2 2 0 0 0-2 2v4h2V5h4V3zm12 0h-4v2h4v4h2V5a2 2 0 0 0-2-2zM5 19v-4H3v4a2 2 0 0 0 2 2h4v-2H5zm16-4v4h-4v2h4a2 2 0 0 0 2-2v-4h-2z"
                              ></path>
                            </svg>
                          {{/if}}
                        </button>
                      </div>
                    {{else if (eq this.previewMediaType "video")}}
                      <div
                        class="hb-media-player hb-media-player--video"
                        {{on "contextmenu" this.blockContextMenu}}
                        {{on "mousedown" this.blockRightMouseDown}}
                      >
                        {{! Show the server thumbnail as a poster until the first frame is available.
                            This avoids a blank/white preview and prevents the player from resizing on play. }}
                        {{#if (and this.previewItem.thumbnail_url (not this.previewHasLoadedData))}}
                          <img
                            class="hb-media-player__poster"
                            alt=""
                            src={{this.previewItem.thumbnail_url}}
                            loading="lazy"
                            decoding="async"
                            {{on "load" this.onPreviewPosterLoad}}
                          />
                        {{/if}}

                        <video
                          class="hb-media-player__media"
                          playsinline
                          preload="none"
                          disablepictureinpicture
                          disableremoteplayback
                          controlsList="nodownload noplaybackrate noremoteplayback"
                          {{didInsert this.registerPreviewMedia}}
                          {{on "loadeddata" this.onPreviewLoadedData}}
                          {{on "loadedmetadata" this.onPreviewVideoMeta}}
                          {{on "timeupdate" this.onPreviewTimeUpdate}}
                          {{on "seeking" this.onPreviewSeeking}}
                          {{on "waiting" this.onPreviewWaiting}}
                          {{on "play" this.onPreviewPlay}}
                          {{on "pause" this.onPreviewPause}}
                          {{on "ended" this.onPreviewEnded}}
                          {{on "volumechange" this.onPreviewVolumeChange}}
                          {{on "error" this.onPlayerError}}
                        ></video>

                        {{#if this.previewOverlayVisible}}
                          <div class={{concat "hb-media-playback-overlay " this.previewOverlayPositionClass}} style={{this.previewOverlayStyle}} aria-hidden="true">
                            {{this.previewOverlayText}}
                          </div>
                        {{/if}}

                        <div
                          class="hb-media-player__overlay"
                          role="button"
                          tabindex="0"
                          aria-label={{if this.previewIsPlaying "Pause" "Play"}}
                          {{on "click" this.togglePreviewPlayback}}
                          {{on "keydown" this.onOverlayKeydown}}
                          {{on "contextmenu" this.blockContextMenu}}
                        ></div>

                        {{#unless this.previewIsPlaying}}
                          <button
                            class="hb-media-player__centerBtn"
                            type="button"
                            aria-label={{if this.previewStreamLoading "Loading" "Play"}}
                            disabled={{this.previewStreamLoading}}
                            {{on "click" this.togglePreviewPlayback}}
                          >
                            {{#if this.previewStreamLoading}}
                              <span class="hb-media-player__spinner" aria-hidden="true"></span>
                            {{else}}
                              {{icon "play"}}
                            {{/if}}
                          </button>
                        {{/unless}}

                        <div class="hb-media-player__controls" {{on "click" this.stopEvent}} {{on "contextmenu" this.blockContextMenu}}>
                          <button
                            class="btn btn-icon hb-media-player__btn"
                            type="button"
                            aria-label={{if this.previewIsPlaying "Pause" "Play"}}
                            disabled={{this.previewStreamLoading}}
                            {{on "click" this.togglePreviewPlayback}}
                          >
                            {{icon (if this.previewIsPlaying "pause" "play")}}
                          </button>

                          <div class="hb-media-player__time" title="Time">
                            {{this.formatPlaybackTime this.previewCurrentTime}} / {{this.formatPlaybackTime this.previewDuration}}
                          </div>

                          <input
                            class="hb-media-player__seek"
                            type="range"
                            min="0"
                            max={{this.previewDuration}}
                            step="0.1"
                            value={{this.previewCurrentTime}}
                            disabled={{not this.previewHasDuration}}
                            {{on "input" this.seekPreview}}
                            {{on "change" this.seekPreview}}
                            {{on "mousedown" this.stopEvent}}
                            {{on "touchstart" this.stopEvent}}
                          />

                          <div class="hb-media-player__volumeGroup" role="group" aria-label="Volume">
                            <button
                              class="btn btn-icon hb-media-player__btn"
                              type="button"
                              aria-label={{if this.previewMuted "Unmute" "Mute"}}
                              title={{if this.previewMuted "Unmute" "Mute"}}
                              {{on "click" this.togglePreviewMute}}
                            >
                              {{#if this.previewMuted}}
                                <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                  <path fill="currentColor" d="M11 4.5v15L6.5 15H3v-6h3.5L11 4.5z"></path>
                                  <path fill="currentColor" d="M15.2 9.2a1 1 0 0 1 1.4 0L21 13.6a1 1 0 0 1-1.4 1.4l-4.4-4.4a1 1 0 0 1 0-1.4z"></path>
                                  <path fill="currentColor" d="M21 10.6a1 1 0 0 1 0 1.4l-4.4 4.4a1 1 0 1 1-1.4-1.4l4.4-4.4a1 1 0 0 1 1.4 0z"></path>
                                </svg>
                              {{else}}
                                <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                  <path fill="currentColor" d="M11 4.5v15L6.5 15H3v-6h3.5L11 4.5z"></path>
                                  <path fill="currentColor" d="M14.7 8.3a1 1 0 0 1 1.4 0 6.5 6.5 0 0 1 0 9.4 1 1 0 0 1-1.4-1.4 4.5 4.5 0 0 0 0-6.6 1 1 0 0 1 0-1.4z"></path>
                                </svg>
                              {{/if}}
                            </button>

                            <input
                              class="hb-media-player__volume"
                              type="range"
                              min="0"
                              max="1"
                              step="0.01"
                              value={{this.previewVolume}}
                              aria-label="Volume"
                              title="Volume"
                              {{on "input" this.setPreviewVolume}}
                              {{on "change" this.setPreviewVolume}}
                              {{on "mousedown" this.stopEvent}}
                              {{on "touchstart" this.stopEvent}}
                            />
                          </div>

                          <button
                            class="btn btn-icon hb-media-player__btn"
                            type="button"
                            aria-label={{if this.previewFullscreenActive "Exit fullscreen" "Fullscreen"}}
                            {{on "click" this.togglePreviewFullscreen}}
                          >
                            {{#if this.previewFullscreenActive}}
                              <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                <path fill="currentColor" d="M9 3H5a2 2 0 0 0-2 2v4h2V5h4V3zm12 0h-4v2h4v4h2V5a2 2 0 0 0-2-2zM5 19v-4H3v4a2 2 0 0 0 2 2h4v-2H5zm16-4v4h-4v2h4a2 2 0 0 0 2-2v-4h-2z"></path>
                                <path fill="currentColor" d="M9 9h2V7H7v4h2V9zm8 0v2h2V7h-4v2h2zm-8 8v-2H7v4h4v-2H9zm8 0h-2v2h4v-4h-2v2z"></path>
                              </svg>
                            {{else}}
                              <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                <path fill="currentColor" d="M9 3H5a2 2 0 0 0-2 2v4h2V5h4V3zm12 0h-4v2h4v4h2V5a2 2 0 0 0-2-2zM5 19v-4H3v4a2 2 0 0 0 2 2h4v-2H5zm16-4v4h-4v2h4a2 2 0 0 0 2-2v-4h-2z"></path>
                              </svg>
                            {{/if}}
                          </button>
                        </div>
                      </div>
                    {{else if (eq this.previewMediaType "audio")}}
                      <div
                        class="hb-media-player hb-media-player--audio"
                        {{on "contextmenu" this.blockContextMenu}}
                        {{on "mousedown" this.blockRightMouseDown}}
                      >
                        {{#if this.audioPlaceholderUrl}}
                          <img class="hb-media-player__poster" alt="" src={{this.audioPlaceholderUrl}} />
                        {{/if}}
                        <audio
                          class="hb-media-player__media"
                          preload="none"
                          disablepictureinpicture
                          disableremoteplayback
                          controlsList="nodownload noplaybackrate noremoteplayback"
                          {{didInsert this.registerPreviewMedia}}
                          {{on "loadedmetadata" this.onPreviewAudioMeta}}
                          {{on "timeupdate" this.onPreviewTimeUpdate}}
                          {{on "play" this.onPreviewPlay}}
                          {{on "pause" this.onPreviewPause}}
                          {{on "ended" this.onPreviewEnded}}
                          {{on "volumechange" this.onPreviewVolumeChange}}
                          {{on "error" this.onPlayerError}}
                        ></audio>

                        <div
                          class="hb-media-player__overlay"
                          role="button"
                          tabindex="0"
                          aria-label={{if this.previewIsPlaying "Pause" "Play"}}
                          {{on "click" this.togglePreviewPlayback}}
                          {{on "keydown" this.onOverlayKeydown}}
                          {{on "contextmenu" this.blockContextMenu}}
                        ></div>

                        {{#unless this.previewIsPlaying}}
                          <button
                            class="hb-media-player__centerBtn"
                            type="button"
                            aria-label={{if this.previewStreamLoading "Loading" "Play"}}
                            disabled={{this.previewStreamLoading}}
                            {{on "click" this.togglePreviewPlayback}}
                          >
                            {{#if this.previewStreamLoading}}
                              <span class="hb-media-player__spinner" aria-hidden="true"></span>
                            {{else}}
                              {{icon "play"}}
                            {{/if}}
                          </button>
                        {{/unless}}

                        <div class="hb-media-player__controls" {{on "click" this.stopEvent}} {{on "contextmenu" this.blockContextMenu}}>
                          <button
                            class="btn btn-icon hb-media-player__btn"
                            type="button"
                            aria-label={{if this.previewIsPlaying "Pause" "Play"}}
                            disabled={{this.previewStreamLoading}}
                            {{on "click" this.togglePreviewPlayback}}
                          >
                            {{icon (if this.previewIsPlaying "pause" "play")}}
                          </button>

                          <div class="hb-media-player__time" title="Time">
                            {{this.formatPlaybackTime this.previewCurrentTime}} / {{this.formatPlaybackTime this.previewDuration}}
                          </div>

                          <input
                            class="hb-media-player__seek"
                            type="range"
                            min="0"
                            max={{this.previewDuration}}
                            step="0.1"
                            value={{this.previewCurrentTime}}
                            disabled={{not this.previewHasDuration}}
                            {{on "input" this.seekPreview}}
                            {{on "change" this.seekPreview}}
                            {{on "mousedown" this.stopEvent}}
                            {{on "touchstart" this.stopEvent}}
                          />

                          <div class="hb-media-player__volumeGroup" role="group" aria-label="Volume">
                            <button
                              class="btn btn-icon hb-media-player__btn"
                              type="button"
                              aria-label={{if this.previewMuted "Unmute" "Mute"}}
                              title={{if this.previewMuted "Unmute" "Mute"}}
                              {{on "click" this.togglePreviewMute}}
                            >
                              {{!-- Use inline SVG for maximum compatibility across Discourse icon sets --}}
                              {{#if this.previewMuted}}
                                <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                  <path fill="currentColor" d="M11 4.5v15L6.5 15H3v-6h3.5L11 4.5z"></path>
                                  <path fill="currentColor" d="M15.2 9.2a1 1 0 0 1 1.4 0L21 13.6a1 1 0 0 1-1.4 1.4l-4.4-4.4a1 1 0 0 1 0-1.4z"></path>
                                  <path fill="currentColor" d="M21 10.6a1 1 0 0 1 0 1.4l-4.4 4.4a1 1 0 1 1-1.4-1.4l4.4-4.4a1 1 0 0 1 1.4 0z"></path>
                                </svg>
                              {{else}}
                                <svg class="hb-media-player__icon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">
                                  <path fill="currentColor" d="M11 4.5v15L6.5 15H3v-6h3.5L11 4.5z"></path>
                                  <path fill="currentColor" d="M14.7 8.3a1 1 0 0 1 1.4 0 6.5 6.5 0 0 1 0 9.4 1 1 0 0 1-1.4-1.4 4.5 4.5 0 0 0 0-6.6 1 1 0 0 1 0-1.4z"></path>
                                </svg>
                              {{/if}}
                            </button>

                            <input
                              class="hb-media-player__volume"
                              type="range"
                              min="0"
                              max="1"
                              step="0.01"
                              value={{this.previewVolume}}
                              aria-label="Volume"
                              title="Volume"
                              {{on "input" this.setPreviewVolume}}
                              {{on "change" this.setPreviewVolume}}
                              {{on "mousedown" this.stopEvent}}
                              {{on "touchstart" this.stopEvent}}
                            />
                          </div>
                        </div>
                      </div>
                    {{/if}}
                  </div>
                </div>

                <div class="hb-media-preview__panel" style={{this.previewPanelStyle}}>
                  <div class="hb-media-preview__panelHeader">
                    <div class="hb-media-preview__titleRow">
                      <div class="hb-media-preview__title">{{this.previewItem.title}}</div>
                    </div>

                    <div class="hb-media-preview__meta">
                      {{#if this.previewItem.uploader_username}}
                        <span class="hb-media-preview__metaItem">
                          {{icon "user"}}
                          <a
                            class="trigger-user-card"
                            href={{concat "/u/" (this.cleanUsername this.previewItem.uploader_username)}}
                            data-user-card={{this.cleanUsername this.previewItem.uploader_username}}
                            title={{this.cleanUsername this.previewItem.uploader_username}}
                            {{on "click" (fn this.handleUploaderUserClick this.previewItem.uploader_username)}}
                          >
                            {{this.cleanUsername this.previewItem.uploader_username}}
                          </a>
                        </span>
                      {{/if}}

                      {{#if this.previewItem.created_at}}
                        <span class="hb-media-preview__metaItem">
                          {{icon "calendar-days"}}
                          {{this.formatCreatedAt this.previewItem.created_at}}
                        </span>
                      {{/if}}

                      {{#if this.previewItem.media_type}}
                        <span class="hb-media-preview__metaItem">
                          {{icon "file"}}
                          {{this.prettyMediaType this.previewItem.media_type}}
                        </span>
                      {{/if}}

                      <span class="hb-media-preview__metaItem">
                        {{icon "eye"}}
                        {{this.previewItem.views_count}} {{i18n "media_gallery.views"}}
                      </span>
                    </div>

                    {{#if (or this.previewItem.gender this.previewItem.tags (and this.isMine this.previewItem.status))}}
                      <div class="hb-media-preview__badges">
                        {{#if (and this.isMine this.previewItem.status)}}
                          <span
                            class={{concat
                              "hb-media-library-badge "
                              (if (eq this.previewItem.status "ready") "hb-media-library-badge--ok" (if (eq this.previewItem.status "failed") "hb-media-library-badge--warn" ""))
                            }}
                          >
                            {{this.previewItem.status}}
                          </span>
                        {{/if}}

                        {{#if this.previewItem.gender}}
                          <span class="hb-media-library-badge">{{this.prettyGender this.previewItem.gender}}</span>
                        {{/if}}

                        {{#if this.previewItem.tags}}
                          {{#each this.previewItem.tags as |t|}}
                            <span class="hb-media-library-badge">{{t}}</span>
                          {{/each}}
                        {{/if}}
                      </div>
                    {{/if}}
                  </div>

                  {{#if this.commentsEnabled}}
                    <div class="hb-media-preview__tabs" role="tablist" aria-label="Media details and comments">
                      <button
                        class={{concat "hb-media-preview__tab " (if (eq this.previewTab "details") "is-active" "")}}
                        type="button"
                        aria-selected={{eq this.previewTab "details"}}
                        {{on "click" (fn this.setPreviewTab "details")}}
                      >
                        Details
                      </button>
                      <button
                        class={{concat "hb-media-preview__tab " (if (eq this.previewTab "comments") "is-active" "")}}
                        type="button"
                        aria-selected={{eq this.previewTab "comments"}}
                        {{on "click" (fn this.setPreviewTab "comments")}}
                      >
                        {{i18n "media_gallery.comments"}} ({{or this.previewItem.comments_count 0}})
                      </button>
                    </div>
                  {{/if}}

                  {{#if (eq this.previewTab "comments")}}
                    <div class="hb-media-comments">
                      {{#if this.commentsError}}
                        <div class="hb-media-comments__error">{{this.commentsError}}</div>
                      {{/if}}

                      <div class="hb-media-comments__list">
                        {{#if this.commentsLoading}}
                          <div class="hb-media-comments__loading">{{i18n "media_gallery.comments_loading"}}</div>
                        {{/if}}

                        {{#if this.commentsHasMoreBefore}}
                          <button
                            class="btn btn-small btn-default hb-media-comments__loadEarlier"
                            type="button"
                            disabled={{this.commentsLoading}}
                            {{on "click" this.loadEarlierComments}}
                          >
                            {{i18n "media_gallery.comments_load_earlier"}}
                          </button>
                        {{/if}}

                        {{#if (gt this.comments.length 0)}}
                          {{#each this.comments key="id" as |comment|}}
                            <article
                              class={{concat "hb-media-comment " (if (eq this.highlightedCommentId comment.id) "is-highlighted" "")}}
                              data-hb-comment-id={{comment.id}}
                            >
                              <a
                                class="hb-media-comment__avatar trigger-user-card"
                                href={{this.commentProfileUrl comment}}
                                data-user-card={{this.commentAuthorUsername comment}}
                                title={{this.commentAuthorUsername comment}}
                                {{on "click" (fn this.handleCommentAuthorClick comment)}}
                              >
                                {{#if (this.commentAvatarUrl comment)}}
                                  <img alt="" src={{this.commentAvatarUrl comment}} loading="lazy" decoding="async" />
                                {{else}}
                                  {{icon "user"}}
                                {{/if}}
                              </a>

                              <div class="hb-media-comment__content">
                                <div class="hb-media-comment__meta">
                                  <a
                                    class="hb-media-comment__user trigger-user-card"
                                    href={{this.commentProfileUrl comment}}
                                    data-user-card={{this.commentAuthorUsername comment}}
                                    {{on "click" (fn this.handleCommentAuthorClick comment)}}
                                  >
                                    {{this.commentAuthorUsername comment}}
                                  </a>
                                  {{#if comment.owner_comment}}
                                    <span class="hb-media-comment__badge">{{i18n "media_gallery.owner_badge"}}</span>
                                  {{/if}}
                                  <span class="hb-media-comment__date">
                                    {{this.formatCommentCreatedAt comment.created_at}}
                                    {{#if (this.commentEdited comment)}}
                                      <span class="hb-media-comment__editedSeparator" aria-hidden="true">·</span>
                                      <span class="hb-media-comment__edited">{{i18n "media_gallery.comment_edited"}}</span>
                                    {{/if}}
                                  </span>
                                  {{#if this.commentLikesEnabled}}
                                    <button
                                      class={{concat "hb-media-like hb-media-comment-like hb-media-comment-like--inline " (if comment.liked "is-liked " "") (if comment._likePending "is-pending" "")}}
                                      type="button"
                                      disabled={{or comment._likePending (not comment.can_like)}}
                                      aria-label={{if comment.liked (i18n "media_gallery.comment_unlike") (i18n "media_gallery.comment_like")}}
                                      title={{if comment.liked (i18n "media_gallery.comment_unlike") (i18n "media_gallery.comment_like")}}
                                      {{on "click" (fn this.toggleCommentLike comment)}}
                                    >
                                      <span class="hb-media-like__count">{{this.commentLikesCount comment}}</span>
                                      {{icon (if comment.liked "heart" "far-heart")}}
                                    </button>
                                  {{/if}}
                                </div>

                                {{#if (this.isEditingComment comment)}}
                                  <div class="hb-media-comment__editBox">
                                    <textarea
                                      value={{this.editingCommentBody}}
                                      maxlength={{this.commentMaxLength}}
                                      disabled={{this.editingCommentSubmitting}}
                                      {{on "input" this.setEditingCommentBody}}
                                    ></textarea>
                                    <div class="hb-media-comment__editFooter">
                                      <span class="hb-media-comments__counter">{{this.editingCommentBody.length}} / {{this.commentMaxLength}}</span>
                                      <div class="hb-media-comment__editActions">
                                        <button
                                          class="btn btn-small btn-primary"
                                          type="button"
                                          disabled={{this.commentEditSaveDisabled}}
                                          {{on "click" (fn this.saveEditedComment comment)}}
                                        >
                                          {{#if this.editingCommentSubmitting}}
                                            {{i18n "media_gallery.comment_editing"}}
                                          {{else}}
                                            {{i18n "media_gallery.comment_edit_save"}}
                                          {{/if}}
                                        </button>
                                        <button
                                          class="btn btn-small btn-default"
                                          type="button"
                                          disabled={{this.editingCommentSubmitting}}
                                          {{on "click" this.cancelEditComment}}
                                        >
                                          {{i18n "media_gallery.comment_edit_cancel"}}
                                        </button>
                                      </div>
                                    </div>
                                  </div>
                                {{else}}
                                  <div class="hb-media-comment__body">{{comment.body}}</div>
                                {{/if}}

                                {{#if (or (this.canDeleteComment comment) this.canReportComments (this.canEditComment comment))}}
                                  <div class="hb-media-comment__actions">
                                    {{#if (this.canReportComment comment)}}
                                      <button
                                        class="btn btn-small btn-default hb-media-comment-report-btn"
                                        type="button"
                                        title={{i18n "media_gallery.report_comment"}}
                                        {{on "click" (fn this.openCommentReportModal comment)}}
                                      >
                                        {{icon "flag"}}
                                        {{i18n "media_gallery.report_comment"}}
                                      </button>
                                    {{/if}}

                                    {{#if (and (this.canEditComment comment) (not (this.isEditingComment comment)))}}
                                      <button
                                        class="btn btn-small btn-default hb-media-comment-edit-btn"
                                        type="button"
                                        title={{i18n "media_gallery.comment_edit"}}
                                        {{on "click" (fn this.startEditComment comment)}}
                                      >
                                        {{i18n "media_gallery.comment_edit"}}
                                      </button>
                                    {{/if}}

                                    {{#if (this.canDeleteComment comment)}}
                                      <button
                                        class="btn btn-small btn-danger hb-media-comment-delete-btn"
                                        type="button"
                                        title={{i18n "media_gallery.comment_delete"}}
                                        {{on "click" (fn this.deleteComment comment)}}
                                      >
                                        {{i18n "media_gallery.comment_delete"}}
                                      </button>
                                    {{/if}}
                                  </div>
                                {{/if}}
                              </div>
                            </article>
                          {{/each}}
                        {{else if this.commentsLoaded}}
                          <div class="hb-media-comments__empty">{{i18n "media_gallery.comments_empty"}}</div>
                        {{/if}}
                      </div>

                      {{#if this.canComment}}
                        <div class="hb-media-comments__composer">
                          <textarea
                            value={{this.commentBody}}
                            maxlength={{this.commentMaxLength}}
                            placeholder={{i18n "media_gallery.comment_placeholder"}}
                            disabled={{this.commentSubmitting}}
                            {{on "input" this.setCommentBody}}
                          ></textarea>
                          <div class="hb-media-comments__composerFooter">
                            <span class="hb-media-comments__counter">{{this.commentBody.length}} / {{this.commentMaxLength}}</span>
                            <button
                              class="btn btn-primary"
                              type="button"
                              disabled={{this.commentSubmitDisabled}}
                              {{on "click" this.submitComment}}
                            >
                              {{#if this.commentSubmitting}}
                                {{i18n "media_gallery.comment_submitting"}}
                              {{else}}
                                {{i18n "media_gallery.comment_submit"}}
                              {{/if}}
                            </button>
                          </div>
                        </div>
                      {{/if}}
                    </div>
                  {{else}}
                    {{#if this.previewItem.description}}
                      <div class="hb-media-preview__description">{{this.previewItem.description}}</div>
                    {{else}}
                      <div class="hb-media-preview__description hb-media-preview__description--empty">{{i18n "media_gallery.no_description"}}</div>
                    {{/if}}
                  {{/if}}

                  <div class="hb-media-preview__panelFooter">
                    {{#if this.canReportMedia}}
                      <button
                        class="btn btn-default hb-media-report-btn"
                        type="button"
                        disabled={{this.previewItem._reportedByMe}}
                        title={{i18n "media_gallery.report_media"}}
                        {{on "click" (fn this.openReportModal this.previewItem)}}
                      >
                        {{icon "flag"}}
                        <span>{{i18n "media_gallery.report_media"}}</span>
                      </button>
                    {{/if}}

                    <div class="hb-media-likeCluster hb-media-likeCluster--lg">
                      <button
                        class={{concat "hb-media-like hb-media-like--lg " (if this.previewItem.liked "is-liked " "") (if this.previewItem._likePending "is-pending" "")}}
                        type="button"
                        disabled={{this.previewItem._likePending}}
                        aria-label={{if this.previewItem.liked "Unlike" "Like"}}
                        {{on "click" (fn this.toggleLike this.previewItem)}}
                      >
                        <span class="hb-media-like__count">{{this.previewItem.likes_count}}</span>
                        {{icon (if this.previewItem.liked "heart" "far-heart")}}
                      </button>
                      {{#if (this.canOpenLikeDetails this.previewItem)}}
                        <button
                          class="hb-media-likeDetailsBtn hb-media-likeDetailsBtn--lg"
                          type="button"
                          title={{i18n "media_gallery.like_details_title"}}
                          aria-label={{i18n "media_gallery.like_details_title"}}
                          {{on "click" (fn this.openLikeDetails this.previewItem)}}
                        >
                          {{icon "users"}}
                          <span>{{i18n "media_gallery.like_details_short"}}</span>
                        </button>
                      {{/if}}
                    </div>
                  </div>
                </div>
              </div>
            {{/if}}
          </div>
        </div>
      </div>
    {{/if}}

    {{!-- Like details modal --}}
    {{#if this.likesModalOpen}}
      <div class="hb-media-library-modal-backdrop hb-media-like-details-backdrop" role="dialog" aria-modal="true" {{on "click" this.closeLikeDetails}}>
        <div class="hb-media-library-modal hb-media-library-modal--form hb-media-like-details-modal" {{on "click" this.stopBackdropClick}}>
          <div class="hb-media-library-modal-header">
            <div class="title">{{i18n "media_gallery.like_details_modal_title"}}</div>
            <button class="btn btn-default" type="button" {{on "click" this.closeLikeDetails}}>
              {{i18n "media_gallery.close"}}
            </button>
          </div>

          <div class="hb-media-library-modal-body hb-media-like-details">
            {{#if this.likesModalLoading}}
              <div class="hb-media-like-details__state">{{i18n "media_gallery.like_details_loading"}}</div>
            {{else if this.likesModalError}}
              <div class="hb-media-like-details__error">{{this.likesModalError}}</div>
            {{else if this.hasLikesModalUsers}}
              <div class="hb-media-like-details__list">
                {{#each this.likesModalUsers as |user|}}
                  <a
                    class="hb-media-like-details__user trigger-user-card"
                    href={{user.profileUrl}}
                    data-user-card={{user.username}}
                    title={{user.username}}
                    {{on "click" (fn this.handleLikeUserClick user)}}
                  >
                    <span class="hb-media-like-details__avatar">
                      {{#if user.avatarUrl}}
                        <img alt="" src={{user.avatarUrl}} loading="lazy" decoding="async" />
                      {{else}}
                        {{icon "user"}}
                      {{/if}}
                    </span>
                    <span class="hb-media-like-details__names">
                      <span class="hb-media-like-details__displayName">{{user.displayUsername}}</span>
                      {{#if user.secondaryName}}
                        <span class="hb-media-like-details__username">{{user.secondaryName}}</span>
                      {{/if}}
                    </span>
                  </a>
                {{/each}}
              </div>
              {{#if this.likesModalLimitedNotice}}
                <div class="hb-media-like-details__notice">{{this.likesModalLimitedNotice}}</div>
              {{/if}}
            {{else if this.likesModalIsEmpty}}
              <div class="hb-media-like-details__state">{{i18n "media_gallery.like_details_empty"}}</div>
            {{/if}}
          </div>
        </div>
      </div>
    {{/if}}

    {{!-- Upload feedback modal: file/upload-related errors and duplicate warnings --}}
    {{#if this.uploadFeedbackOpen}}
      <div class="hb-media-library-modal-backdrop hb-media-library-upload-feedback-backdrop" role="alertdialog" aria-modal="true" {{on "click" this.dismissUploadFeedback}}>
        <div class={{concat "hb-media-library-modal hb-media-library-modal--form hb-media-library-modal--upload-feedback hb-media-library-modal--upload-feedback-" this.uploadFeedbackType}} {{on "click" this.stopBackdropClick}}>
          <div class="hb-media-library-modal-header">
            <div class="title">{{this.uploadFeedbackTitle}}</div>
            <button class="btn btn-default" type="button" disabled={{this.uploadBusy}} {{on "click" this.dismissUploadFeedback}}>
              Close
            </button>
          </div>

          <div class="hb-media-library-modal-body hb-media-upload-feedback">
            <div class="hb-media-upload-feedback__message">{{this.uploadFeedbackMessage}}</div>

            {{#if this.duplicateUploadDetails}}
              <div class="hb-media-upload-feedback__details">
                {{#if this.duplicateUploadDetails.filename}}
                  <div><strong>Selected file:</strong> {{this.duplicateUploadDetails.filename}}</div>
                {{/if}}
                {{#if this.duplicateUploadDetails.existing_title}}
                  <div><strong>Existing item:</strong> {{this.duplicateUploadDetails.existing_title}}</div>
                {{/if}}
                {{#if this.duplicateUploadDetails.existing_uploader_username}}
                  <div><strong>Uploaded by:</strong> {{this.duplicateUploadDetails.existing_uploader_username}}</div>
                {{/if}}
              </div>
            {{/if}}

            {{#if this.pendingDuplicateUploadPayload}}
              <div class="hb-muted hb-media-upload-feedback__hint">
                Continuing will create a separate media item for the file you selected.
              </div>
              <div class="hb-media-library-actions-row">
                <button class="btn btn-primary" type="button" disabled={{this.uploadBusy}} {{on "click" this.confirmDuplicateUpload}}>
                  {{#if this.uploadBusy}}
                    Creating…
                  {{else}}
                    Create duplicate item anyway
                  {{/if}}
                </button>
                <button class="btn btn-default" type="button" disabled={{this.uploadBusy}} {{on "click" this.cancelDuplicateUpload}}>
                  Cancel
                </button>
              </div>
            {{else}}
              <div class="hb-media-library-actions-row">
                <button class="btn btn-primary" type="button" disabled={{this.uploadBusy}} {{on "click" this.dismissUploadFeedback}}>
                  OK
                </button>
              </div>
            {{/if}}
          </div>
        </div>
      </div>
    {{/if}}

    {{!-- Report modal --}}
    {{#if this.reportOpen}}
      <div class="hb-media-library-modal-backdrop" role="dialog" aria-modal="true" {{on "click" this.closeReportModal}}>
        <div class="hb-media-library-modal hb-media-library-modal--form hb-media-library-modal--report" {{on "click" this.stopBackdropClick}}>
          <div class="hb-media-library-modal-header">
            <div class="title">{{this.reportModalTitle}}</div>
            <button class="btn btn-default" type="button" disabled={{this.reportBusy}} {{on "click" this.closeReportModal}}>
              {{i18n "media_gallery.report_cancel"}}
            </button>
          </div>

          <div class="hb-media-library-modal-body">
            {{#if this.reportItem}}
              <p class="hb-media-report__intro">
                <strong>{{this.reportIntroTitle}}</strong>
              </p>
              {{#if this.reportIntroBody}}
                <p class="hb-media-report__comment-preview">{{this.reportIntroBody}}</p>
              {{/if}}
            {{/if}}

            {{#if this.reportError}}
              <div class="hb-media-report__error">{{this.reportError}}</div>
            {{/if}}

            <div class="hb-media-library-form-grid">
              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.report_reason_label"}}</label>
                <select value={{this.reportReason}} disabled={{this.reportBusy}} {{on "change" this.setReportReason}}>
                  {{#each this.reportReasons as |reason|}}
                    <option value={{reason.id}} selected={{eq this.reportReason reason.id}}>{{reason.label}}</option>
                  {{/each}}
                </select>
              </div>

              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.report_message_label"}}</label>
                <textarea
                  rows="5"
                  maxlength="1200"
                  value={{this.reportMessage}}
                  placeholder={{i18n "media_gallery.report_message_placeholder"}}
                  disabled={{this.reportBusy}}
                  {{on "input" this.setReportMessage}}
                ></textarea>
              </div>
            </div>

            <div class="hb-media-library-actions-row">
              <button class="btn btn-default" type="button" disabled={{this.reportBusy}} {{on "click" this.closeReportModal}}>
                {{i18n "media_gallery.report_cancel"}}
              </button>

              <button class="btn btn-danger" type="button" disabled={{this.reportSubmitDisabled}} {{on "click" this.submitReport}}>
                {{#if this.reportBusy}}
                  {{i18n "media_gallery.report_submitting"}}
                {{else}}
                  {{i18n "media_gallery.report_submit"}}
                {{/if}}
              </button>
            </div>
          </div>
        </div>
      </div>
    {{/if}}

    {{!-- Edit modal --}}
    {{#if this.editOpen}}
      <div class="hb-media-library-modal-backdrop" role="dialog" aria-modal="true" {{on "click" this.closeEditModal}}>
        <div class="hb-media-library-modal hb-media-library-modal--form" {{on "click" this.handleEditModalClick}}>
          <div class="hb-media-library-modal-header">
            <div class="title">{{i18n "media_gallery.edit_item_title"}}</div>
            <button class="btn btn-default" type="button" disabled={{this.editBusy}} {{on "click" this.closeEditModal}}>
              {{i18n "media_gallery.cancel"}}
            </button>
          </div>

          <div class="hb-media-library-modal-body">
            <div class="hb-media-library-form-grid">
              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.title_label"}}</label>
                <input
                  type="text"
                  value={{this.editTitle}}
                  placeholder={{i18n "media_gallery.title_placeholder"}}
                  maxlength="200"
                  {{on "input" this.setEditTitle}}
                />
              </div>

              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.description_label"}}</label>
                <textarea rows="5" maxlength="4000" value={{this.editDescription}} {{on "input" this.setEditDescription}}></textarea>
              </div>

              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.tags_plain_label"}}</label>

                <div class="hb-multi-select" data-hb-ms="edit">
                  <div class="hb-multi-select__control">
                    <div class="hb-multi-select__pills">
                      {{#each this.editTagsSelected as |t|}}
                        <span class="hb-multi-select__pill">
                          <span class="hb-multi-select__pill-text">{{t}}</span>
                          <button type="button" class="hb-multi-select__remove" {{on "click" (fn this.removeEditTag t)}}>
                            ×
                          </button>
                        </span>
                      {{/each}}

                      <input
                        class="hb-multi-select__input"
                        type="text"
                        placeholder={{i18n "media_gallery.tag_search_placeholder"}}
                        value={{this.editTagsQuery}}
                        maxlength="40"
                        {{on "focus" this.openEditTags}}
                        {{on "input" this.onEditTagsQuery}}
                        {{on "keydown" this.onEditTagsKeydown}}
                      />
                    </div>

                    <button type="button" class="hb-multi-select__toggle" {{on "click" this.openEditTags}} aria-label={{i18n "media_gallery.tag_toggle_aria"}}>
                      +
                    </button>
                  </div>

                  {{#if this.editTagsOpen}}
                    <div class="hb-multi-select__menu">
                      {{#if (gt this.editTagSuggestions.length 0)}}
                        {{#each this.editTagSuggestions as |opt|}}
                          <div class="hb-multi-select__option" {{on "mousedown" (fn this.addEditTag opt)}}>
                            {{opt}}
                          </div>
                        {{/each}}
                      {{else}}
                        <div class="hb-multi-select__empty">{{i18n "media_gallery.tag_no_matches"}}</div>
                      {{/if}}
                    </div>
                  {{/if}}
                </div>
              </div>

              <div class="hb-field hb-field--span2">
                <label class="form-label">{{i18n "media_gallery.gender_label"}}</label>
                <select {{on "change" this.setEditGender}} value={{this.editGender}}>
                  <option value="" selected={{eq this.editGender ""}}>{{i18n "media_gallery.genders.select_placeholder"}}</option>
                  <option value="male" selected={{eq this.editGender "male"}}>{{i18n "media_gallery.genders.male"}}</option>
                  <option value="female" selected={{eq this.editGender "female"}}>{{i18n "media_gallery.genders.female"}}</option>
                  <option value="both" selected={{eq this.editGender "both"}}>{{i18n "media_gallery.genders.both"}}</option>
                  <option value="non_binary" selected={{eq this.editGender "non_binary"}}>{{i18n "media_gallery.genders.non_binary"}}</option>
                  <option value="objects" selected={{eq this.editGender "objects"}}>{{i18n "media_gallery.genders.objects"}}</option>
                  <option value="other" selected={{eq this.editGender "other"}}>{{i18n "media_gallery.genders.other"}}</option>
                </select>
              </div>
            </div>

            <div class="hb-media-library-actions-row">
              <button class="btn btn-default" type="button" disabled={{this.editBusy}} {{on "click" this.closeEditModal}}>
                {{i18n "media_gallery.cancel"}}
              </button>

              <button class="btn btn-primary" type="button" disabled={{this.editSubmitDisabled}} {{on "click" this.confirmEdit}}>
                {{#if this.editBusy}}
                  {{i18n "media_gallery.saving"}}
                {{else}}
                  {{i18n "media_gallery.save_changes"}}
                {{/if}}
              </button>
            </div>
          </div>
        </div>
      </div>
    {{/if}}

    {{!-- Delete confirmation modal --}}
    {{#if this.deleteOpen}}
      <div class="hb-media-library-modal-backdrop" role="dialog" aria-modal="true" {{on "click" this.closeDeleteConfirm}}>
        <div class="hb-media-library-modal" {{on "click" this.stopBackdropClick}}>
          <div class="hb-media-library-modal-header">
            <div class="title">{{i18n "media_gallery.delete_item_title"}}</div>
            <button class="btn btn-default" type="button" disabled={{this.deleteBusy}} {{on "click" this.closeDeleteConfirm}}>
              {{i18n "media_gallery.cancel"}}
            </button>
          </div>

          <div class="hb-media-library-modal-body">
            <p class="danger-text">{{i18n "media_gallery.delete_confirm_prompt"}}</p>
            <p>{{i18n "media_gallery.delete_confirm_irreversible"}}</p>

            {{#if this.deleteItem}}
              <p><strong>{{this.deleteItem.title}}</strong></p>
            {{/if}}

            <div class="hb-media-library-actions-row">
              <button class="btn btn-default" type="button" disabled={{this.deleteBusy}} {{on "click" this.closeDeleteConfirm}}>
                {{i18n "media_gallery.cancel"}}
              </button>

              <button class="btn btn-danger" type="button" disabled={{this.deleteBusy}} {{on "click" this.confirmDelete}}>
                {{#if this.deleteBusy}}
                  {{i18n "media_gallery.deleting"}}
                {{else}}
                  {{i18n "media_gallery.delete_permanently"}}
                {{/if}}
              </button>
            </div>
          </div>
        </div>
      </div>
    {{/if}}
  </section>
  </template>

}
