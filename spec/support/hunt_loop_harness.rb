# frozen_string_literal: true

# The hunt-loop harness HuntingBuddy#hunt examples run under: a fake clock, a
# pause and a clear that give up instead of spinning, and Lich's nil answers.
# Shared by spec/hunting_buddy_spec.rb (which also self-tests it) and
# spec/hunting_buddy_combat_trainer_contract_spec.rb; include it in the
# example group:
#
#   require_relative 'support/hunt_loop_harness'
#   RSpec.describe HuntingBuddy do
#     include HuntLoopHarness
#
module HuntLoopHarness
  # #hunt loops until something tells it to stop, and every wait in it is a
  # `pause`. With pause stubbed to a no-op, a broken loop exit spins forever
  # and rspec hangs until CI kills it, instead of failing one example.
  #
  # bound_hunt_loop stubs buddy.pause to move a fake Time.now forward by the
  # seconds paused (1 when called bare, as Lich's pause does; '2m', '1h' and
  # '1d' count as minutes, hours and days, as lich-5 global_defs.rb pause
  # reads them) and to fail the example once pause has been called more than
  # max_pauses times. It also stubs buddy.clear, which #hunt calls once at the
  # top of every loop tick, to fail the example after more than max_ticks
  # ticks, so a loop that stops pausing still cannot spin forever. on_pause,
  # when given, is called with the clock after each pause has moved it, so an
  # example can change the world partway through a wait (for example publish
  # $COMBAT_TRAINER at fake +5 s). Every example that runs the real #hunt
  # calls it in place of stubbing pause and clear. The returned clock answers
  # #pauses (pause calls so far), #ticks (clear calls so far) and #elapsed
  # (fake seconds since the hunt began).
  #
  # Time.now and buddy.monotonic_seconds (the clock the hunt's duration is
  # timed with) are faked, both moved by the same pauses. A wait timed with
  # Process.clock_gettime called directly (or anything else) would never
  # time out under this harness.
  #
  # @param buddy [HuntingBuddy] the hunting-buddy whose pause and clear are stubbed
  # @param max_pauses [Integer] pause calls allowed before the example fails
  # @param max_ticks [Integer] clear calls (loop ticks) allowed before the example fails
  # @param on_pause [#call, nil] called with the clock after each pause has moved it
  # @return [Struct] the fake clock: #pauses, #ticks, #elapsed (seconds, Float)
  def bound_hunt_loop(buddy, max_pauses: 500, max_ticks: 500, on_pause: nil)
    clock = Struct.new(:start, :now, :pauses, :ticks) do
      def elapsed = now - start
    end.new(Time.at(1_765_000_000), Time.at(1_765_000_000), 0, 0)
    allow(Time).to receive(:now) { clock.now }
    allow(buddy).to receive(:monotonic_seconds) { clock.now.to_f }
    allow(buddy).to receive(:pause) do |seconds = 1|
      clock.pauses += 1
      if clock.pauses > max_pauses
        RSpec::Expectations.fail_with(
          "#hunt never left its loop: pause was called more than #{max_pauses} times " \
          "(fake clock at +#{clock.elapsed.to_i}s)"
        )
      end
      clock.now += lich_pause_seconds(seconds)
      on_pause&.call(clock)
    end
    allow(buddy).to receive(:clear) do
      clock.ticks += 1
      if clock.ticks > max_ticks
        RSpec::Expectations.fail_with(
          "#hunt never left its loop: it ran more than #{max_ticks} ticks " \
          "(#{clock.pauses} pauses, fake clock at +#{clock.elapsed.to_i}s)"
        )
      end
    end
    clock
  end

  # Seconds a Lich pause(num) sleeps: the m/h/d suffixes of lich-5
  # global_defs.rb pause, else num.to_f.
  #
  # @param num [Numeric, String] what was passed to pause (1, 0.5, '2m', '1h', '1d')
  # @return [Float] the seconds that pause sleeps
  def lich_pause_seconds(num)
    case num.to_s
    when /m/ then num.to_s.sub('m', '').to_f * 60
    when /h/ then num.to_s.sub('h', '').to_f * 3600
    when /d/ then num.to_s.sub('d', '').to_f * 86_400
    else num.to_f
    end
  end

  # Under Lich, nil answers any message it lacks with nil: lich-5
  # lib/common/class_exts/nilclass.rb gives NilClass a method_missing that
  # returns nil. rspec does not load that patch, so an example that leaves
  # nil where Lich code sends it a message (for example #hunt's start wait
  # reading $COMBAT_TRAINER.running while the handle is still nil) calls this
  # to get Lich's answer for those messages, in that example only (rspec-mocks
  # resets nil after it).
  #
  # @param messages [Array<Symbol>] the messages nil answers with nil
  # @return [void]
  def stub_lich_nil(*messages)
    config = RSpec::Mocks.configuration
    previous = config.allow_message_expectations_on_nil
    config.allow_message_expectations_on_nil = true
    messages.each { |message| allow(nil).to receive(message).and_return(nil) }
  ensure
    config.allow_message_expectations_on_nil = previous
  end
end
