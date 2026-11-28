; $&* clojure -M convert.clj input.ics output.html

(ns ical-converter
  (:require [clojure.string :as str]))

(defn unfold [content]
  (str/split-lines (str/replace content #"\r?\n[ \t]" "")))

(defn parse-property [line]
  (when-let [[_ key params value] (re-matches #"([^;:]+)((?:;[^:]*)?):(.*)" line)]
    (let [field (keyword (str/lower-case key))]
      (when (#{:rrule :rdate :exrule :exdate :recurrence-id} field)
        (throw (ex-info "Recurring events are unsupported" {})))
      (when (#{:dtstart :dtend} field)
        (when (or (re-find #"(?i)(?:^|;)TZID=" params)
                  (not (re-matches #"[0-9]{8}T[0-9]{6}Z" value)))
          (throw (ex-info "Expected a UTC timestamp" {}))))
      [field value])))

(defn parse-event [lines]
  (let [event (into {} (keep parse-property lines))]
    (when-not (and (:dtstart event) (:summary event))
      (throw (ex-info "Event requires DTSTART and SUMMARY" {})))
    event))

(defn parse-ics
  "Parse iCalendar file content into sequence of event maps. O(lines) single pass."
  [content]
  (->> (unfold content)
       (reduce
        (fn [{:keys [events current in-event?]} line]
          (let [trimmed (str/trim line)]
            (cond
              (= trimmed "BEGIN:VEVENT")
              {:events events :current [] :in-event? true}

              (= trimmed "END:VEVENT")
              {:events (conj events (parse-event current))
               :current []
               :in-event? false}

              in-event?
              {:events events
               :current (conj current line)
               :in-event? true}

              :else
              {:events events :current current :in-event? in-event?})))
        {:events [] :current [] :in-event? false})
       :events))

(defn format-datetime
  "Format ISO datetime string YYYYMMDDTHHMMSSZ to readable format"
  [dt-str]
  (if dt-str
    (let [cleaned (str/replace dt-str #"[TZ]" " ")]
      (str/trim cleaned))
    ""))

(defn escape-html [s]
  (str/escape (or s "") {\& "&amp;" \< "&lt;" \> "&gt;" \" "&quot;" \' "&#39;"}))

(defn event->html-row
  "Transform single event into HTML table row"
  [event]
  (let [{:keys [dtstart dtend summary location description]} event
        start (format-datetime dtstart)
        end (format-datetime dtend)]
    (str "<tr>"
         (apply str (map #(str "<td>" (escape-html %) "</td>")
                         [start end summary location description]))
         "</tr>\n")))

(defn events->html
  "Transform events into complete HTML document"
  [events]
  (let [sorted-events (->> events
                           (filter :dtstart)
                           (filter :summary)
                           (sort-by :dtstart))]
    (str "<!DOCTYPE html>\n"
         "<html>\n"
         "<head>\n"
         "  <meta charset=\"UTF-8\">\n"
         "  <title>Schedule</title>\n"
         "  <style>\n"
         "    table { border-collapse: collapse; width: 100%; }\n"
         "    th, td { border: 1px solid #ddd; padding: 8px; text-align: left; }\n"
         "    th { background-color: #4CAF50; color: white; }\n"
         "  </style>\n"
         "</head>\n"
         "<body>\n"
         "  <h1>Event Schedule</h1>\n"
         "  <table>\n"
         "    <thead>\n"
         "      <tr>\n"
         "        <th>Start</th>\n"
         "        <th>End</th>\n"
         "        <th>Summary</th>\n"
         "        <th>Location</th>\n"
         "        <th>Description</th>\n"
         "      </tr>\n"
         "    </thead>\n"
         "    <tbody>\n"
         (->> sorted-events
              (map event->html-row)
              (str/join ""))
         "    </tbody>\n"
         "  </table>\n"
         "</body>\n"
         "</html>\n")))

(defn -main [& args]
  (when (not= (count args) 2)
    (println "Usage: clojure -M convert.clj input.ics output.html")
    (System/exit 1))

  (let [[input-file output-file] args]
    (try
      (let [content (slurp input-file)
            events (parse-ics content)]
        (when (empty? events)
          (throw (Exception. "No valid events found in iCalendar file")))
        (let [html (events->html events)]
          (spit output-file html)
          (println (str "Successfully converted " (count events) " events to " output-file))))
      (catch java.io.FileNotFoundException e
        (println (str "Error: Input file not found - " input-file))
        (System/exit 1))
      (catch Exception e
        (println (str "Error: " (.getMessage e)))
        (System/exit 1)))))

(apply -main *command-line-args*)
