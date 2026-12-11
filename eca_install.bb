#!/usr/bin/env bb
;; Upgrades the eca server binary that eca_setup.sh installed
;; (~/.local/bin/eca) to the version pinned in pinned-versions.txt.
;;
;; SECURITY MODEL
;;   * Nothing is resolved from "latest".  The only version this script will
;;     ever install is the one in pinned-versions.txt, which ships in the
;;     reviewed plugin commit together with the SHA-256 of the archive.
;;   * The archive is hashed and compared to the pinned digest BEFORE it is
;;     extracted, and nothing downloaded is executed until that check passes.
;;   * No GitHub API / release-metadata request is made at all.
;;   * Only a binary that eca_setup.sh itself installed (marker file
;;     ~/.cache/omarchy-eca/managed-eca) is ever replaced; an eca the user
;;     installed or configured is left alone.
;;   * Never downgrades.
;;
;; Output — single JSON line:
;;   {"status":"up-to-date"|"updated"|"failed"|"skipped",
;;    "current":"0.161.2", "latest":"0.178.0", "path":"…/eca", "error":"…"}
;;
;; Usage: bb eca_install.bb [--force]   (--force ignores the 24h failure backoff)
(ns eca-install
  (:require [babashka.fs :as fs]
            [babashka.process :as p]
            [cheshire.core :as json]
            [clojure.string :as str])
  (:import (java.security MessageDigest)))

;; Honour $HOME (as eca_setup.sh does); the JVM property ignores it.
(def home        (or (System/getenv "HOME") (System/getProperty "user.home")))
(def plugin-dir  (str (fs/parent (fs/absolutize *file*))))
(def pins-file   (str (fs/path plugin-dir "pinned-versions.txt")))
(def bin-eca     (str (fs/path home ".local" "bin" "eca")))
(def cache-dir   (str (fs/path (or (System/getenv "XDG_CACHE_HOME") (str home "/.cache")) "omarchy-eca")))
(def log-file    (str (fs/path cache-dir "install.log")))
(def fail-stamp  (str (fs/path cache-dir "last-eca-failure")))
(def managed-marker (str (fs/path cache-dir "managed-eca")))
(def tmp-zip     (str (fs/path cache-dir "eca-download.zip")))
(def tmp-dir     (str (fs/path cache-dir "eca-extract")))

(def force? (some #{"--force"} *command-line-args*))

;; ---- logging ---------------------------------------------------------------

(defn log! [& parts]
  (fs/create-dirs cache-dir)
  (try (fs/set-posix-file-permissions cache-dir "rwx------") (catch Exception _ nil))
  (spit log-file (str "[" (java.time.Instant/now) "] " (str/join " " parts) "\n") :append true))

;; ---- platform and pins -----------------------------------------------------

(defn platform []
  (case (str/trim (:out @(p/process ["uname" "-m"] {:out :string :err :string})))
    "x86_64"  "static-linux-amd64"
    "aarch64" "linux-aarch64"
    nil))

(defn read-pin
  "Returns {:version :sha256} for component/platform from pinned-versions.txt."
  [component plat]
  (when (fs/exists? pins-file)
    (some (fn [line]
            (let [[c v p sha] (str/split (str/trim line) #"\s+")]
              (when (and c (not (str/starts-with? c "#"))
                         (= c component) (= p plat)
                         (re-matches #"\d+\.\d+\.\d+" (str v))
                         (re-matches #"[0-9a-f]{64}" (str sha)))
                {:version v :sha256 sha})))
          (str/split-lines (slurp pins-file)))))

;; ---- version helpers -------------------------------------------------------

(defn parse-semver [s]
  (when-let [m (re-find #"(\d+)\.(\d+)\.(\d+)" (str s))]
    (mapv parse-long (rest m))))

(defn semver> [a b]
  (let [av (parse-semver a) bv (parse-semver b)]
    (and av bv (pos? (compare av bv)))))

(defn current-version []
  (when (and (fs/regular-file? bin-eca) (fs/executable? bin-eca))
    (try
      (let [r @(p/process [bin-eca "--version"] {:out :string :err :string})]
        (when (zero? (:exit r))
          (re-find #"\d+\.\d+\.\d+" (:out r))))
      (catch Exception _ nil))))

;; ---- failure backoff -------------------------------------------------------

(defn backoff? []
  (and (not force?)
       (fs/exists? fail-stamp)
       (< (- (System/currentTimeMillis) (.lastModified (fs/file fail-stamp)))
          (* 24 3600 1000))))

;; ---- download and verify ---------------------------------------------------

(defn download! [url dest]
  (log! "Downloading" url)
  (let [r @(p/process ["curl" "-fL" "--silent" "--show-error"
                        "--proto" "=https" "--proto-redir" "=https"
                        "--connect-timeout" "30" "--max-time" "300"
                        "--output" dest url]
                      {:out :string :err :string})]
    (when-not (zero? (:exit r))
      (throw (ex-info (str "curl failed: " (str/trim (:err r))) {}))))
  (when (< (if (fs/exists? dest) (fs/size dest) 0) 1000000)
    (throw (ex-info "Downloaded file too small" {}))))

(defn sha256-file [file]
  (let [md  (MessageDigest/getInstance "SHA-256")
        buf (byte-array 65536)]
    (with-open [in (java.io.FileInputStream. (str file))]
      (loop []
        (let [n (.read in buf)]
          (when (pos? n) (.update md buf 0 n) (recur)))))
    (apply str (map #(format "%02x" (bit-and % 0xff)) (.digest md)))))

(defn verify-sha256!
  "Throws unless `file` hashes to the digest pinned in the reviewed repo."
  [file expected]
  (let [actual (sha256-file file)]
    (when-not (= actual expected)
      (throw (ex-info (str "sha256 mismatch (expected " expected ", got " actual
                           ") — refusing to execute") {})))
    (log! "sha256 verified:" actual)))

(defn update-binary! [plat {:keys [version sha256]}]
  (let [url (str "https://github.com/editor-code-assistant/eca/releases/download/"
                 version "/eca-native-" plat ".zip")]
    (fs/create-dirs (fs/parent bin-eca))
    (download! url tmp-zip)
    (verify-sha256! tmp-zip sha256)           ; before extract / execute
    (fs/delete-tree tmp-dir)
    (fs/create-dirs tmp-dir)
    (let [r @(p/process ["unzip" "-qq" "-o" tmp-zip "-d" tmp-dir] {:out :string :err :string})]
      (when-not (zero? (:exit r))
        (throw (ex-info (str "unzip failed: " (str/trim (:err r))) {}))))
    (let [extracted (or (some #(when (and (fs/regular-file? %) (= "eca" (fs/file-name %))) (str %))
                              (file-seq (fs/file tmp-dir)))
                        (throw (ex-info "eca binary not found in zip" {})))
          tmp-bin   (str bin-eca ".new")]
      (fs/copy extracted tmp-bin {:replace-existing true})
      (fs/set-posix-file-permissions tmp-bin "rwxr-xr-x")
      (let [{:keys [exit]} @(p/process [tmp-bin "--version"] {:out :string :err :string})]
        (when-not (zero? exit)
          (fs/delete-if-exists tmp-bin)
          (throw (ex-info "Downloaded binary failed version check" {}))))
      (fs/move tmp-bin bin-eca {:replace-existing true}))
    (fs/delete-if-exists tmp-zip)
    (fs/delete-tree tmp-dir)
    (spit managed-marker version)
    (log! "Updated" bin-eca "to" version)))

;; ---- main ------------------------------------------------------------------

(defn -main []
  (fs/create-dirs cache-dir)
  (let [plat    (platform)
        pin     (some->> plat (read-pin "eca"))
        latest  (:version pin)
        current (current-version)]
    (log! "eca_install.bb" (if force? "--force" "") "current=" (or current "none")
          "pinned=" (or latest "none") "bin=" bin-eca)
    (cond
      (nil? pin)
      {:status "skipped" :current current :path bin-eca
       :error (str "No pinned eca for platform " (or plat "unknown"))}

      ;; Not ours (user-installed, or setup hasn't run): never overwrite.
      (not (fs/exists? managed-marker))
      {:status "skipped" :current current :latest latest :path bin-eca}

      (not current)
      {:status "skipped" :current current :latest latest :path bin-eca
       :error "Managed eca binary is missing or not runnable — run setup again"}

      (not (semver> latest current))
      {:status "up-to-date" :current current :latest latest :path bin-eca}

      (backoff?)
      {:status "skipped" :current current :latest latest :path bin-eca
       :error "Previous upgrade failed — retrying after 24h"}

      :else
      (try
        (update-binary! plat pin)
        (fs/delete-if-exists fail-stamp)
        {:status "updated" :current latest :latest latest :path bin-eca}
        (catch Exception e
          (log! "Update failed:" (ex-message e))
          (fs/delete-if-exists tmp-zip)
          (spit fail-stamp "")
          {:status "failed" :current current :latest latest :error (ex-message e)})))))

(when (= *file* (System/getProperty "babashka.file"))
  (println (json/generate-string
            (try (-main)
                 (catch Exception e
                   (log! "Fatal:" (ex-message e))
                   {:status "failed" :error (or (ex-message e) (str e))}))))
  (shutdown-agents))
