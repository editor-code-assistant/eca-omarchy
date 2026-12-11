(ns pins-test
  "Guards the supply-chain pinning: every runtime binary the installers can
  fetch must be pinned to an exact version and SHA-256 in pinned-versions.txt,
  and nothing may resolve \"latest\" at runtime."
  (:require [babashka.fs :as fs]
            [clojure.string :as str]
            [clojure.test :refer [deftest is testing]]))

(def root (str (fs/parent (fs/parent (fs/absolutize *file*)))))
(defn- slurp-root [f] (slurp (str root "/" f)))

(def pins
  (->> (str/split-lines (slurp-root "pinned-versions.txt"))
       (map str/trim)
       (remove #(or (str/blank? %) (str/starts-with? % "#")))
       (map #(str/split % #"\s+"))))

(deftest pin-file-format
  (is (seq pins))
  (doseq [[c v p sha :as row] pins]
    (testing (str row)
      (is (= 4 (count row)))
      (is (#{"bb" "eca"} c))
      (is (re-matches #"\d+\.\d+\.\d+" v))
      (is (re-matches #"[0-9a-f]{64}" sha)))))

(deftest every-supported-platform-is-pinned
  (let [have (set (map (juxt first #(nth % 2)) pins))]
    (doseq [k [["bb" "linux-amd64-static"] ["bb" "linux-aarch64-static"]
               ["eca" "static-linux-amd64"] ["eca" "linux-aarch64"]]]
      (is (contains? have k) (str "missing pin " k)))))

(deftest no-duplicate-pins
  (let [ks (map (juxt first #(nth % 2)) pins)]
    (is (= (count ks) (count (set ks))))))

(deftest installers-never-resolve-latest
  (doseq [f ["eca_setup.sh" "eca_install.bb"]]
    (let [src (slurp-root f)]
      (is (not (re-find #"releases/latest" src)) (str f " must not query releases/latest"))
      (is (not (re-find #"api\.github\.com" src)) (str f " must not call the GitHub API"))
      (is (not (re-find #"\.sha256\"?\)|sha_url" src)) (str f " must not fetch a checksum from the release")))))
