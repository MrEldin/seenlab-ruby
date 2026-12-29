# frozen_string_literal: true

require "digest"
require "json"
require "net/http"
require "uri"

module Seenlab
  # A client for your project. Make one when your app starts and keep it.
  #
  # Every call returns at once: a background thread sends the events. Nothing here ever raises.
  class Client
    EVENTS = "https://api.seenlab.io/api/t/events"
    MAX_QUEUE = 1000
    MAX_BATCH = 50

    # key:: your project key, from Seenlab: Money, Connect. Without one the client does nothing (handy in tests)
    # debug:: prints one line for everything that is sent, with the server's answer
    # endpoint:: where events go; only useful for tests
    def initialize(key, debug: false, endpoint: EVENTS, flush_interval: nil)
      @key = key.to_s.strip
      @debug = debug
      @uri = URI(endpoint)
      @until = nil
      @every = flush_interval || (debug ? 1 : 10)
      @off = !@key.match?(/\Asl_[a-z0-9]{10}\z/)
      fresh
      if @off
        say "\"#{@key}\" is not a project key. Copy it from Seenlab: Money, Connect. Nothing is sent."
      else
        at_exit { close(3) }
      end
    end

    # A customer made an account. Counted once per customer.
    def signup(customer_id, country: nil)
      add(customer_id, { n: "signup" }, country)
    end

    # A customer saw your prices. Counted once per customer.
    def paywall(customer_id, country: nil)
      add(customer_id, { n: "paywall" }, country)
    end

    # A customer started a free trial. Counted once per customer.
    def trial(customer_id, country: nil)
      add(customer_id, { n: "trial" }, country)
    end

    # A customer paid. With a transaction id the same payment never counts twice.
    def purchase(customer_id, amount, currency = "USD", transaction_id = nil, country: nil)
      value = Float(amount, exception: false) || 0.0
      unless value.finite? && value.positive?
        say "purchase ignored: the amount must be more than 0"
        return
      end
      event = { n: "purchase", v: value, cur: (currency || "USD").to_s.scrub("").upcase }
      event[:tx] = transaction_id.to_s.scrub("") unless transaction_id.to_s.empty?
      add(customer_id, event, country)
    end

    # Anything else, under the name you give it (at most 40 characters).
    def track(customer_id, name, country: nil)
      name = name.to_s.scrub("").strip[0, 40]
      if name.empty?
        say "an event without a name is ignored"
        return
      end
      add(customer_id, { n: name }, country)
    end

    # Sends everything that waits and returns when it is done. Only needed where the process stops right away
    # (AWS Lambda, scripts).
    def flush
      check_fork
      deliver
      nil
    rescue StandardError => e
      say "error: #{e.message}"
    end

    # Sends what is left, for at most +timeout+ seconds, and stops. Runs by itself when Ruby exits.
    def close(timeout = 10)
      return if @off

      @retry_at = 0
      @until = now + timeout
      flush
      @off = true
      nil
    end

    private

    def fresh
      @queue = []
      @lock = Mutex.new    # guards the queue
      @sending = Mutex.new # one sender at a time
      @wake = Queue.new
      @failures = 0
      @retry_at = 0
      @thread = nil
      @pid = Process.pid
    end

    # Puma and Sidekiq fork: threads do not come along, and what waits belongs to the parent.
    def check_fork
      fresh if @pid != Process.pid
    end

    def add(customer_id, event, country)
      return if @off

      person = person(customer_id)
      if person.empty?
        say "#{event[:n]} ignored: it needs a customer id"
        return
      end
      event[:t] = (Time.now.to_f * 1000).to_i
      co = country.to_s.match?(/\A[A-Za-z]{2}\z/) ? country.to_s.upcase : nil
      check_fork
      full = @lock.synchronize do
        @queue << { u: person, co: co, e: event }
        @queue.shift while @queue.size > MAX_QUEUE
        @thread = Thread.new { run } unless @thread&.alive?
        @queue.size >= 20
      end
      @wake << true if full && @wake.empty?
      nil
    rescue StandardError => e
      say "error: #{e.message}"
    end

    # The server reads 8 to 64 letters, digits and dashes. Any other id (42, an email…) is sent as a hash, always the
    # same one.
    def person(id)
      text = id.to_s
      return text if text.empty? || text.match?(/\A[A-Za-z0-9-]{8,64}\z/)

      Digest::SHA256.hexdigest(text)[0, 40]
    end

    def run
      until @off
        nap([@every, @retry_at - now].max)
        begin
          deliver
        rescue StandardError => e
          say "error: #{e.message}"
        end
      end
    end

    # Waits, or less when the queue is full and the server is not in trouble.
    def nap(seconds)
      stop = now + seconds
      while (left = stop - now).positive? && !@off
        sleep([left, 0.25].min)
        break if !@wake.empty? && @retry_at <= now
      end
      @wake.clear
    end

    def deliver
      @sending.synchronize do
        while !@off && now >= @retry_at
          part = @lock.synchronize do
            first = @queue.first
            # a batch belongs to one customer
            first && @queue.select { |q| q[:u] == first[:u] && q[:co] == first[:co] }.first(MAX_BATCH)
          end
          break unless part

          answered(part, *post(part))
        end
      end
    end

    def post(part)
      body = { k: @key, u: part[0][:u], pf: "server", co: part[0][:co], sdk: "ruby/#{VERSION}", e: part.map { |q| q[:e] } }.compact
      left = @until ? [[@until - now, 0.1].max, 10].min : 10
      http = Net::HTTP.new(@uri.host, @uri.port)
      http.use_ssl = @uri.scheme == "https"
      http.open_timeout = left
      http.read_timeout = left
      http.max_retries = 0
      response = http.post(@uri.request_uri, JSON.generate(body), "Content-Type" => "application/json", "User-Agent" => "seenlab-ruby/#{VERSION}")
      answer = begin
        JSON.parse(response.body)
      rescue StandardError
        {}
      end
      [response.code.to_i, answer.is_a?(Hash) ? answer : {}]
    rescue StandardError => e # no connection, no answer in time
      [0, { "error" => e.message }]
    end

    def answered(part, status, answer)
      names = part.map { |q| q[:e][:n] }.join(", ")
      if status == 401
        @off = true
        @lock.synchronize { @queue.clear }
        say "the server does not know this project key. Copy it from Seenlab: Money, Connect. Nothing more is sent."
      elsif [0, 408, 429].include?(status) || status >= 500
        wait = [300, 5 * 2**[@failures, 9].min].min
        @failures += 1
        @retry_at = now + wait
        say "#{names} not sent (#{status.zero? ? "no connection: #{answer['error']}" : status}), kept for the next try in #{wait} s"
      else
        @failures = 0
        @lock.synchronize { @queue.reject! { |q| part.any? { |p| p.equal?(q) } } }
        say(status < 300 ? "sent #{names} → #{status}, counted #{answer['counted'] || 0} of #{part.size}" : "the server refused #{names} (#{status}): #{answer['error'] || 'no reason given'}")
      end
    end

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def say(line)
      warn "[Seenlab] #{line}" if @debug
      nil
    end
  end
end
