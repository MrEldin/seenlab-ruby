# frozen_string_literal: true

# Without a test framework, so it runs on every Ruby the client supports: ruby test/client_test.rb

require "json"
require "rbconfig"
require "socket"
require_relative "../lib/seenlab"

KEY = "sl_abcdefghij"

class Stub
  attr_accessor :status
  attr_reader :bodies, :url

  def initialize
    @status = 200
    @bodies = []
    @server = TCPServer.new("127.0.0.1", 0)
    @url = "http://127.0.0.1:#{@server.addr[1]}/api/t/events"
    @thread = Thread.new do
      loop do
        socket = @server.accept
        head = +""
        head << socket.gets until head.end_with?("\r\n\r\n")
        @bodies << JSON.parse(socket.read(head[/content-length: (\d+)/i, 1].to_i))
        answer = '{"ok":true,"counted":1}'
        socket.write("HTTP/1.1 #{@status} X\r\nContent-Length: #{answer.size}\r\nConnection: close\r\n\r\n#{answer}")
        socket.close
      end
    end
  end

  def close
    @thread.kill
    @server.close
  end
end

$failed = 0
def test(what)
  stub = Stub.new
  yield stub, Seenlab.new(KEY, endpoint: stub.url)
  puts "ok   #{what}"
rescue StandardError => e
  $failed += 1
  puts "FAIL #{what}\n     #{e.message} #{e.backtrace.first(3)}"
ensure
  stub&.close
end

def same(expected, actual)
  raise "expected #{expected.inspect}, got #{actual.inspect}" unless expected == actual
end

test "one batch per customer, in the server's words" do |stub, client|
  client.signup("customer-0001", country: "de")
  client.purchase("customer-0002", 49, "eur", "inv_1")
  client.track("customer-0002", "report made")
  client.flush
  a, b = stub.bodies
  same({ "k" => KEY, "u" => "customer-0001", "pf" => "server", "co" => "DE", "sdk" => "ruby/1.0.0" }, a.reject { |k| k == "e" })
  same ["signup"], a["e"].map { |e| e["n"] }
  same "customer-0002", b["u"]
  same true, (b["e"][0].delete("t") / 1000 - Time.now.to_i).abs < 5
  same({ "n" => "purchase", "v" => 49.0, "cur" => "EUR", "tx" => "inv_1" }, b["e"][0])
  same "report made", b["e"][1]["n"]
end

test "ids the server cannot read are sent as a hash" do |stub, client|
  client.signup(42)
  client.signup("someone@example.com")
  client.signup(nil)
  client.flush
  same 2, stub.bodies.size
  same "73475cb40a568e8da8a045ced110137e159f890a", stub.bodies[0]["u"]
  same true, stub.bodies[1]["u"].match?(/\A[0-9a-f]{40}\z/)
end

test "kept while the server is down" do |stub, client|
  stub.status = 503
  client.signup("customer-0001")
  2.times { client.flush }
  same 1, stub.bodies.size
  stub.status = 200
  client.close
  same 2, stub.bodies.size
  same stub.bodies[0]["e"], stub.bodies[1]["e"]
end

test "an unknown key stops the client" do |stub, client|
  stub.status = 401
  2.times do
    client.signup("customer-0001")
    client.flush
  end
  same 1, stub.bodies.size
end

test "the thread sends by itself, 50 at most in one request" do |stub, _|
  client = Seenlab.new(KEY, endpoint: stub.url, flush_interval: 0.05)
  120.times { |i| client.track("customer-0001", "e#{i}") }
  200.times { stub.bodies.sum { |b| b["e"].size } == 120 ? break : sleep(0.02) }
  same 120, stub.bodies.sum { |b| b["e"].size }
  same true, stub.bodies.all? { |b| b["e"].size <= 50 }
end

test "never raises" do |_, _|
  [Seenlab.new(nil), Seenlab.new("nope"), Seenlab.new(KEY, endpoint: "http://127.0.0.1:1/")].each do |client|
    client.signup("customer-0001")
    client.purchase("customer-0001", "x")
    client.purchase("customer-0001", Float::NAN)
    client.purchase("customer-0001", nil)
    client.track("customer-0001", nil)
    client.track("customer-0001", "bad \xff")
    client.flush
    client.close
  end
end

test "sends what is left when ruby exits, and works after a fork" do |stub, client|
  code = "require 'seenlab'; Seenlab.new('#{KEY}', endpoint: '#{stub.url}').signup('customer-0001')"
  same true, system(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", code)
  same 1, stub.bodies.size
  client.signup("customer-0002")
  if Process.respond_to?(:fork)
    Process.wait(fork do
      client.signup("customer-0003")
      client.flush
      exit!(0)
    end)
  end
  client.flush
  same %w[customer-0001 customer-0002 customer-0003], stub.bodies.map { |b| b["u"] }.sort
end

$stdout.flush
exit!($failed.zero? ? 0 : 1)
