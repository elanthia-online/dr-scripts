require_relative 'spec_helper'
require 'tmpdir'
require 'fileutils'
require_relative 'support/hunt_loop_harness'

# HuntingBuddy's initialize depends on the full Lich runtime (parse_args,
# get_settings, get_data, etc.), so we extract the class via load_lic_class
# and test methods on bare-allocated instances with injected state.
#
# Top-level code (the handle reset, before_dying, HuntingBuddy.new.main)
# runs only in the "script's entry" examples (run_lic_entry); keep it to
# calls into methods tested here.
# Every test is self-contained and reads top-to-bottom without chasing
# helpers (DAMP principle).

load_lic_class('hunting-buddy.lic', 'HuntingBuddy')
# The real loot process, for over_box_limit?'s box count. LootProcess's class
# body reads CTGameLine::LINE_START, so CTGameLine loads first, as in the script.
load_lic_module('combat-trainer.lic', 'CTGameLine')
load_lic_module('combat-trainer.lic', 'CTItemNames')
load_lic_module('combat-trainer.lic', 'CTHands')
load_lic_class('combat-trainer.lic', 'LootProcess')

RSpec.describe HuntingBuddy do
  # ===========================================================================
  # Hunt-loop harness: a fake clock and a pause that gives up
  # ===========================================================================
  #
  # bound_hunt_loop, lich_pause_seconds and stub_lich_nil live in
  # spec/support/hunt_loop_harness.rb, shared with the hunting-buddy <->
  # CombatTrainer contract spec; the examples below test them.
  include HuntLoopHarness

  describe 'the hunt-loop harness (bound_hunt_loop)' do
    let(:buddy) { HuntingBuddy.allocate }

    it 'moves the fake clock by the seconds paused, 1 for a bare pause' do
      clock = bound_hunt_loop(buddy)

      buddy.pause
      buddy.pause(2.5)

      expect(clock.pauses).to eq(2)
      expect(clock.elapsed).to eq(3.5)
      expect(Time.now - clock.start).to eq(3.5)
    end

    it "reads Lich's m, h and d pause suffixes as minutes, hours and days" do
      clock = bound_hunt_loop(buddy)

      buddy.pause('2m')
      buddy.pause('1h')
      buddy.pause('1d')

      expect(clock.elapsed).to eq(120 + 3600 + 86_400)
    end

    it 'calls on_pause with the clock after each pause has moved it' do
      seen = []
      bound_hunt_loop(buddy, on_pause: ->(clock) { seen << clock.elapsed })

      buddy.pause
      buddy.pause(2)

      expect(seen).to eq([1, 3])
    end

    it 'fails the example on the pause after max_pauses' do
      bound_hunt_loop(buddy, max_pauses: 3)
      3.times { buddy.pause }

      expect { buddy.pause }
        .to raise_error(RSpec::Expectations::ExpectationNotMetError, /pause was called more than 3 times \(fake clock at \+3s\)/)
    end

    it 'fails the example on the tick after max_ticks, even when nothing pauses' do
      clock = bound_hunt_loop(buddy, max_ticks: 3)
      3.times { buddy.clear }

      expect { buddy.clear }
        .to raise_error(RSpec::Expectations::ExpectationNotMetError, /ran more than 3 ticks \(0 pauses/)
      expect(clock.ticks).to eq(4)
    end

    it "answers nil.running with nil, as Lich's NilClass patch does, only after stub_lich_nil(:running)" do
      expect { nil.running }.to raise_error(NoMethodError)

      stub_lich_nil(:running)

      expect(nil.running).to be_nil
      expect(RSpec::Mocks.configuration.allow_message_expectations_on_nil).to be_nil
    end
  end

  # ===========================================================================
  # Plugin Registry (class-level)
  # ===========================================================================

  describe '.registered_plugins' do
    after(:each) do
      # Clean up: remove any plugins registered during test
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'starts as an empty array' do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      expect(HuntingBuddy.registered_plugins).to eq([])
    end

    it 'is readable but not directly writable from outside' do
      expect(HuntingBuddy).to respond_to(:registered_plugins)
      expect(HuntingBuddy).not_to respond_to(:registered_plugins=)
    end
  end

  describe '.register_plugin' do
    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'appends a plugin instance to the registry' do
      plugin = Object.new
      HuntingBuddy.register_plugin(plugin)

      expect(HuntingBuddy.registered_plugins).to include(plugin)
    end

    it 'preserves insertion order for multiple plugins' do
      plugin_a = Object.new
      plugin_b = Object.new

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      expect(HuntingBuddy.registered_plugins).to eq([plugin_a, plugin_b])
    end

    it 'allows the same plugin instance to be registered twice' do
      plugin = Object.new
      HuntingBuddy.register_plugin(plugin)
      HuntingBuddy.register_plugin(plugin)

      expect(HuntingBuddy.registered_plugins.size).to eq(2)
    end
  end

  # ===========================================================================
  # fire_hook (private, tested via send)
  # ===========================================================================

  describe '#fire_hook' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'returns nil when no plugins are registered' do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])

      result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

      expect(result).to be_nil
    end

    it 'skips plugins that do not implement the hook' do
      plugin_without_hook = Object.new
      HuntingBuddy.register_plugin(plugin_without_hook)

      result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

      expect(result).to be_nil
    end

    it 'returns the first non-nil result from a plugin' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin).to receive(:find_room).and_return(true)
      HuntingBuddy.register_plugin(plugin)

      result = buddy.send(:fire_hook, :find_room, buddy, ['zone1'], 1234)

      expect(result).to eq(true)
    end

    it 'returns nil when plugin returns nil (decline)' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin).to receive(:find_room).and_return(nil)
      HuntingBuddy.register_plugin(plugin)

      result = buddy.send(:fire_hook, :find_room, buddy, ['zone1'], 1234)

      expect(result).to be_nil
    end

    it 'stops at the first non-nil result and does not call subsequent plugins' do
      plugin_a = double('plugin_a')
      allow(plugin_a).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin_a).to receive(:find_room).and_return(false)

      plugin_b = double('plugin_b')
      allow(plugin_b).to receive(:respond_to?).with(:find_room).and_return(true)

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

      expect(result).to eq(false)
      expect(plugin_b).not_to have_received(:respond_to?)
    end

    it 'skips first plugin returning nil and returns second plugin result' do
      plugin_a = double('plugin_a')
      allow(plugin_a).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin_a).to receive(:find_room).and_return(nil)

      plugin_b = double('plugin_b')
      allow(plugin_b).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin_b).to receive(:find_room).and_return(true)

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

      expect(result).to eq(true)
    end

    context 'when a plugin raises an exception' do
      it 'catches the error and continues to next plugin' do
        exploding_plugin = double('exploding_plugin')
        allow(exploding_plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(exploding_plugin).to receive(:find_room).and_raise(RuntimeError, 'boom')
        allow(exploding_plugin).to receive(:class).and_return(Class.new { def self.name; 'ExplodingPlugin'; end })

        good_plugin = double('good_plugin')
        allow(good_plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(good_plugin).to receive(:find_room).and_return(true)

        HuntingBuddy.register_plugin(exploding_plugin)
        HuntingBuddy.register_plugin(good_plugin)

        # Enable debug mode so the rescue branch logs (covers that code path)
        $debug_mode_hunting = true
        result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)
        $debug_mode_hunting = nil

        expect(result).to eq(true)
      end

      it 'returns nil if all plugins raise exceptions' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(plugin).to receive(:find_room).and_raise(RuntimeError, 'kaboom')
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'BrokenPlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

        expect(result).to be_nil
      end

      it 'suppresses error logging when debug mode is off' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(plugin).to receive(:find_room).and_raise(RuntimeError, 'silent boom')
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'SilentPlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        $debug_mode_hunting = nil
        buddy.send(:fire_hook, :find_room, buddy, [], 1234)

        # No echo output expected when debug mode is off
        expect($displayed_messages).not_to include(a_string_matching(/SilentPlugin/))
      end
    end

    it 'distinguishes false (handled, negative) from nil (declined)' do
      # A plugin returning false means "I handled this and the answer is no"
      # A plugin returning nil means "I don't handle this, ask the next plugin"
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
      allow(plugin).to receive(:find_room).and_return(false)
      HuntingBuddy.register_plugin(plugin)

      result = buddy.send(:fire_hook, :find_room, buddy, [], 1234)

      expect(result).to eq(false)
      expect(result).not_to be_nil
    end
  end

  # ===========================================================================
  # notify_hook (private, tested via send)
  # ===========================================================================

  describe '#notify_hook' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'does nothing when no plugins are registered' do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])

      # Should not raise
      expect { buddy.send(:notify_hook, :after_initialize, buddy) }.not_to raise_error
    end

    it 'calls all plugins that implement the hook' do
      plugin_a = double('plugin_a')
      allow(plugin_a).to receive(:respond_to?).with(:after_hunt).and_return(true)
      allow(plugin_a).to receive(:after_hunt)

      plugin_b = double('plugin_b')
      allow(plugin_b).to receive(:respond_to?).with(:after_hunt).and_return(true)
      allow(plugin_b).to receive(:after_hunt)

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      buddy.send(:notify_hook, :after_hunt, buddy, hunting_room: 1234, counter: 60)

      expect(plugin_a).to have_received(:after_hunt).with(buddy, hunting_room: 1234, counter: 60)
      expect(plugin_b).to have_received(:after_hunt).with(buddy, hunting_room: 1234, counter: 60)
    end

    it 'skips plugins that do not implement the hook' do
      plugin_with = double('plugin_with')
      allow(plugin_with).to receive(:respond_to?).with(:cleanup).and_return(true)
      allow(plugin_with).to receive(:cleanup)

      plugin_without = Object.new

      HuntingBuddy.register_plugin(plugin_with)
      HuntingBuddy.register_plugin(plugin_without)

      buddy.send(:notify_hook, :cleanup, buddy)

      expect(plugin_with).to have_received(:cleanup).with(buddy)
    end

    context 'when a plugin raises an exception' do
      it 'continues calling remaining plugins' do
        exploding_plugin = double('exploding_plugin')
        allow(exploding_plugin).to receive(:respond_to?).with(:before_hunt).and_return(true)
        allow(exploding_plugin).to receive(:before_hunt).and_raise(RuntimeError, 'explosion')
        allow(exploding_plugin).to receive(:class).and_return(Class.new { def self.name; 'Exploder'; end })

        survivor_plugin = double('survivor_plugin')
        allow(survivor_plugin).to receive(:respond_to?).with(:before_hunt).and_return(true)
        allow(survivor_plugin).to receive(:before_hunt)

        HuntingBuddy.register_plugin(exploding_plugin)
        HuntingBuddy.register_plugin(survivor_plugin)

        buddy.send(:notify_hook, :before_hunt, buddy, hunting_room: 5000)

        expect(survivor_plugin).to have_received(:before_hunt).with(buddy, hunting_room: 5000)
      end

      it 'does not propagate exceptions to the caller' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:cleanup).and_return(true)
        allow(plugin).to receive(:cleanup).and_raise(RuntimeError, 'cleanup failed')
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'FailPlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        expect { buddy.send(:notify_hook, :cleanup, buddy) }.not_to raise_error
      end
    end

    it 'ignores return values from plugins (unlike fire_hook)' do
      plugin = Object.new
      def plugin.hunt_status(*_args, **_kwargs); :break; end

      HuntingBuddy.register_plugin(plugin)

      # notify_hook does not use plugin return values as control flow
      # (unlike fire_hook which returns the first non-nil result).
      # It returns the result of Array#each (the array), not a plugin value.
      result = buddy.send(:notify_hook, :hunt_status, buddy, counter: 0, duration: 30)

      expect(result).not_to eq(:break)
    end
  end

  # ===========================================================================
  # method_missing / respond_to_missing? (plugin API forwarding)
  # ===========================================================================

  describe '#method_missing' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'forwards unknown methods to plugins that implement them' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:force_relocation!).and_return(true)
      allow(plugin).to receive(:force_relocation!).with(15082).and_return(true)
      HuntingBuddy.register_plugin(plugin)

      result = buddy.force_relocation!(15082)

      expect(result).to eq(true)
      expect(plugin).to have_received(:force_relocation!).with(15082)
    end

    it 'raises NoMethodError when no plugin implements the method' do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])

      expect { buddy.nonexistent_method }.to raise_error(NoMethodError)
    end

    it 'forwards to the first plugin that responds, ignoring others' do
      plugin_a = double('plugin_a')
      allow(plugin_a).to receive(:respond_to?).with(:custom_api).and_return(true)
      allow(plugin_a).to receive(:custom_api).and_return('from_a')

      plugin_b = double('plugin_b')
      # plugin_b should never be checked since plugin_a handles it

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      result = buddy.custom_api

      expect(result).to eq('from_a')
    end

    it 'falls through to next plugin if first does not respond' do
      plugin_a = double('plugin_a')
      allow(plugin_a).to receive(:respond_to?).with(:only_on_b).and_return(false)

      plugin_b = double('plugin_b')
      allow(plugin_b).to receive(:respond_to?).with(:only_on_b).and_return(true)
      allow(plugin_b).to receive(:only_on_b).and_return('from_b')

      HuntingBuddy.register_plugin(plugin_a)
      HuntingBuddy.register_plugin(plugin_b)

      result = buddy.only_on_b

      expect(result).to eq('from_b')
    end
  end

  describe '#respond_to_missing?' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'returns true when a plugin implements the method' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:force_relocation!).and_return(true)
      HuntingBuddy.register_plugin(plugin)

      expect(buddy.respond_to?(:force_relocation!)).to be true
    end

    it 'returns false when no plugin implements the method' do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])

      expect(buddy.respond_to?(:totally_unknown_method)).to be false
    end

    it 'still returns true for built-in methods like stop_hunting' do
      expect(buddy.respond_to?(:stop_hunting)).to be true
    end
  end

  # ===========================================================================
  # State Accessors (attr_reader / attr_accessor)
  # ===========================================================================

  describe 'state accessors' do
    let(:buddy) { HuntingBuddy.allocate }

    describe 'attr_reader :settings' do
      it 'exposes settings for plugin read access' do
        settings = OpenStruct.new(hometown: 'Crossing')
        buddy.instance_variable_set(:@settings, settings)

        expect(buddy.settings.hometown).to eq('Crossing')
      end

      it 'does not allow writing settings from outside' do
        expect(buddy).not_to respond_to(:settings=)
      end
    end

    describe 'attr_reader :hunting_data' do
      it 'exposes hunting_data for plugin read access' do
        data = OpenStruct.new(hunting_zones: { 'zone1' => [1, 2, 3] })
        buddy.instance_variable_set(:@hunting_data, data)

        expect(buddy.hunting_data.hunting_zones).to include('zone1')
      end
    end

    describe 'attr_reader :hunting_zones' do
      it 'exposes hunting_zones for plugin read access' do
        zones = { 'zone1' => [100, 200], 'zone2' => [300] }
        buddy.instance_variable_set(:@hunting_zones, zones)

        expect(buddy.hunting_zones).to eq(zones)
      end
    end

    describe 'attr_reader :hunting_info' do
      it 'exposes hunting_info for plugin read access' do
        info = [{ 'args' => ['farm'], zone: 'zone1' }]
        buddy.instance_variable_set(:@hunting_info, info)

        expect(buddy.hunting_info).to eq(info)
      end
    end

    describe 'attr_accessor :my_room_claim' do
      it 'allows reading and writing my_room_claim' do
        buddy.my_room_claim = 15082

        expect(buddy.my_room_claim).to eq(15082)
      end

      it 'defaults to nil when not set' do
        expect(buddy.my_room_claim).to be_nil
      end
    end

    describe 'attr_accessor :need_relocation' do
      it 'allows reading and writing need_relocation' do
        buddy.need_relocation = true

        expect(buddy.need_relocation).to be true
      end
    end

    describe 'attr_accessor :stopped_for_bleeding' do
      it 'allows reading and writing stopped_for_bleeding' do
        buddy.stopped_for_bleeding = true

        expect(buddy.stopped_for_bleeding).to be true
      end
    end
  end

  # ===========================================================================
  # Hook Integration Points (verify hooks fire at correct lifecycle points)
  # ===========================================================================

  describe 'lifecycle hook integration' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    # We can't call initialize/hunt/etc. directly (they need the full runtime),
    # but we CAN verify the hook methods exist and are callable.

    it 'has fire_hook as a private method' do
      expect(buddy.private_methods).to include(:fire_hook)
    end

    it 'has notify_hook as a private method' do
      expect(buddy.private_methods).to include(:notify_hook)
    end

    it 'does not expose fire_hook or notify_hook publicly' do
      expect(buddy.public_methods).not_to include(:fire_hook)
      expect(buddy.public_methods).not_to include(:notify_hook)
    end

    it 'keeps break_requested? and invoke_every_plugin private' do
      expect(buddy.private_methods).to include(:break_requested?, :invoke_every_plugin)
      expect(buddy.public_methods).not_to include(:break_requested?, :invoke_every_plugin)
    end
  end

  # ===========================================================================
  # Plugin Loading
  # ===========================================================================

  describe '.load_plugins' do
    let(:dir) { Dir.mktmpdir('hunting-buddy-plugins') }

    # Each plugin file appends its own name to $hb_loaded when it is loaded.
    def write_plugin(name, body = nil)
      File.write(File.join(dir, name), body || "$hb_loaded << #{name.inspect}\n")
    end

    before { $hb_loaded = [] }

    after do
      FileUtils.remove_entry(dir)
      $hb_loaded = nil
    end

    it 'loads hunting-buddy-plugin-*.rb files in name order' do
      write_plugin('hunting-buddy-plugin-zeta.rb')
      write_plugin('hunting-buddy-plugin-alpha.rb')

      HuntingBuddy.load_plugins(dir)

      expect($hb_loaded).to eq(['hunting-buddy-plugin-alpha.rb', 'hunting-buddy-plugin-zeta.rb'])
    end

    it 'ignores files that do not follow the naming convention' do
      write_plugin('some-other-plugin.rb')
      write_plugin('hunting-buddy-plugin-notes.txt')

      HuntingBuddy.load_plugins(dir)

      expect($hb_loaded).to be_empty
    end

    it 'reports a plugin that raises and still loads the others' do
      write_plugin('hunting-buddy-plugin-a-broken.rb', "raise 'boom'\n")
      write_plugin('hunting-buddy-plugin-b-fine.rb')

      HuntingBuddy.load_plugins(dir)

      expect($hb_loaded).to eq(['hunting-buddy-plugin-b-fine.rb'])
      expect(displayed_messages).to include('Failed to load hunting-buddy plugin hunting-buddy-plugin-a-broken.rb: boom')
    end

    it 'reports a plugin with a syntax error and still loads the others' do
      write_plugin('hunting-buddy-plugin-a-typo.rb', "def broken(\n")
      write_plugin('hunting-buddy-plugin-b-fine.rb')

      expect { HuntingBuddy.load_plugins(dir) }.not_to raise_error

      expect($hb_loaded).to eq(['hunting-buddy-plugin-b-fine.rb'])
      expect(displayed_messages.grep(/Failed to load hunting-buddy plugin hunting-buddy-plugin-a-typo\.rb/)).not_to be_empty
    end
  end

  # ===========================================================================
  # Adversarial: Edge Cases and Concurrency
  # ===========================================================================

  describe 'adversarial edge cases' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    context 'when a plugin modifies the registry during iteration' do
      it 'does not crash if a plugin registers another plugin during a hook' do
        sneaky_plugin = Object.new
        def sneaky_plugin.respond_to?(method, *); method == :after_initialize || super; end

        def sneaky_plugin.after_initialize(_buddy)
          new_plugin = Object.new
          HuntingBuddy.register_plugin(new_plugin)
          nil
        end

        HuntingBuddy.register_plugin(sneaky_plugin)

        # Ruby's Array#each tolerates appends during iteration
        expect { buddy.send(:notify_hook, :after_initialize, buddy) }.not_to raise_error
      end
    end

    context 'when fire_hook receives false vs nil' do
      it 'treats false as a definitive answer (not the same as nil/decline)' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(plugin).to receive(:find_room).and_return(false)
        HuntingBuddy.register_plugin(plugin)

        result = buddy.send(:fire_hook, :find_room, buddy, [], 0)

        # false means "I handled it and the answer is no"
        expect(result).to eq(false)
      end

      it 'treats 0 as a definitive answer (truthy non-nil)' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:hunt_tick).and_return(true)
        allow(plugin).to receive(:hunt_tick).and_return(0)
        HuntingBuddy.register_plugin(plugin)

        result = buddy.send(:fire_hook, :hunt_tick, buddy, counter: 0)

        expect(result).to eq(0)
      end

      it 'treats empty string as a definitive answer (truthy non-nil)' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(plugin).to receive(:find_room).and_return('')
        HuntingBuddy.register_plugin(plugin)

        result = buddy.send(:fire_hook, :find_room, buddy, [], 0)

        expect(result).to eq('')
      end
    end

    context 'when plugin raises different exception types' do
      it 'catches StandardError subclasses' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:cleanup).and_return(true)
        allow(plugin).to receive(:cleanup).and_raise(ArgumentError, 'bad args')
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'ArgPlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        expect { buddy.send(:notify_hook, :cleanup, buddy) }.not_to raise_error
      end

      it 'catches NameError (e.g. undefined constant in plugin)' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:before_hunt).and_return(true)
        allow(plugin).to receive(:before_hunt).and_raise(NameError, 'undefined local variable')
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'NamePlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        expect { buddy.send(:notify_hook, :before_hunt, buddy, hunting_room: 1) }.not_to raise_error
      end

      it 'catches TypeError (e.g. nil method call in plugin)' do
        plugin = double('plugin')
        allow(plugin).to receive(:respond_to?).with(:hunt_tick).and_return(true)
        allow(plugin).to receive(:hunt_tick).and_raise(TypeError, "no implicit conversion of nil")
        allow(plugin).to receive(:class).and_return(Class.new { def self.name; 'TypePlugin'; end })

        HuntingBuddy.register_plugin(plugin)

        result = buddy.send(:fire_hook, :hunt_tick, buddy, counter: 5)

        expect(result).to be_nil
      end
    end

    context 'when a plugin recurses without end (SystemStackError)' do
      it 'isolates it in a decision hook and asks the next plugin' do
        runaway = Class.new { def find_room(*) = raise(SystemStackError, 'stack level too deep') }.new
        answer = Class.new { def find_room(*) = :mine }.new
        HuntingBuddy.register_plugin(runaway)
        HuntingBuddy.register_plugin(answer)

        expect(buddy.send(:fire_hook, :find_room, buddy, [], 1)).to eq(:mine)
      end

      it 'isolates it in a notification hook and still calls the rest' do
        seen = []
        runaway = Class.new { def cleanup(*) = raise(SystemStackError, 'stack level too deep') }.new
        listener = Object.new
        listener.define_singleton_method(:cleanup) { |*| seen << :cleanup }
        HuntingBuddy.register_plugin(runaway)
        HuntingBuddy.register_plugin(listener)

        expect { buddy.send(:notify_hook, :cleanup, buddy) }.not_to raise_error
        expect(seen).to eq([:cleanup])
      end
    end

    context 'when a plugin raises a ScriptError' do
      it 'isolates a NotImplementedError in a decision hook and asks the next plugin' do
        abstract = Class.new { def find_room(*) = raise(NotImplementedError, 'todo') }.new
        answer = Class.new { def find_room(*) = :mine }.new
        HuntingBuddy.register_plugin(abstract)
        HuntingBuddy.register_plugin(answer)

        expect(buddy.send(:fire_hook, :find_room, buddy, [], 1)).to eq(:mine)
      end

      it 'isolates a NotImplementedError in a notification hook and still calls the rest' do
        seen = []
        abstract = Class.new { def cleanup(*) = raise(NotImplementedError, 'todo') }.new
        listener = Object.new
        listener.define_singleton_method(:cleanup) { |*| seen << :cleanup }
        HuntingBuddy.register_plugin(abstract)
        HuntingBuddy.register_plugin(listener)

        expect { buddy.send(:notify_hook, :cleanup, buddy) }.not_to raise_error
        expect(seen).to eq([:cleanup])
      end
    end

    context 'with many plugins registered' do
      it 'calls all 10 plugins for a notify_hook' do
        plugins = 10.times.map do |i|
          plugin = double("plugin_#{i}")
          allow(plugin).to receive(:respond_to?).with(:hunt_status).and_return(true)
          allow(plugin).to receive(:hunt_status)
          HuntingBuddy.register_plugin(plugin)
          plugin
        end

        buddy.send(:notify_hook, :hunt_status, buddy, counter: 60, duration: 30)

        plugins.each do |p|
          expect(p).to have_received(:hunt_status).once
        end
      end

      it 'stops at first responder in fire_hook even with 10 plugins' do
        first_plugin = double('first')
        allow(first_plugin).to receive(:respond_to?).with(:find_room).and_return(true)
        allow(first_plugin).to receive(:find_room).and_return(true)
        HuntingBuddy.register_plugin(first_plugin)

        9.times do
          plugin = double('uncalled')
          HuntingBuddy.register_plugin(plugin)
        end

        result = buddy.send(:fire_hook, :find_room, buddy, [], 0)

        expect(result).to eq(true)
      end
    end

    context 'with zero plugins' do
      before { HuntingBuddy.instance_variable_set(:@registered_plugins, []) }

      it 'fire_hook returns nil harmlessly' do
        expect(buddy.send(:fire_hook, :any_hook)).to be_nil
      end

      it 'notify_hook completes harmlessly' do
        expect { buddy.send(:notify_hook, :any_hook) }.not_to raise_error
      end

      it 'method_missing raises NoMethodError as normal' do
        expect { buddy.unknown_plugin_method }.to raise_error(NoMethodError)
      end
    end
  end

  # ===========================================================================
  # break_requested? (break dispatch, hunt_tick)
  # ===========================================================================

  describe '#break_requested? (break dispatch)' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $debug_mode_hunting = false
    end

    def plugin_returning(value)
      plugin = Object.new
      plugin.define_singleton_method(:hunt_tick) { |*, **| value }
      HuntingBuddy.register_plugin(plugin)
    end

    it 'is false when no plugin is registered' do
      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(false)
    end

    it 'is false when no plugin returns the symbol :break' do
      [false, true, :continue, 'break', 0].each { |value| plugin_returning(value) }

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(false)
    end

    it 'is true when a later plugin returns :break after earlier ones return false and :continue' do
      plugin_returning(false)
      plugin_returning(:continue)
      plugin_returning(:break)

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(true)
    end

    it 'counts a plugin that raises as not asking to stop, and still asks the rest' do
      raiser = Object.new
      raiser.define_singleton_method(:hunt_tick) { |*, **| raise NotImplementedError, 'not yet' }
      HuntingBuddy.register_plugin(raiser)
      plugin_returning(:break)

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(true)
    end

    it 'is false when the only plugin raises' do
      raiser = Object.new
      raiser.define_singleton_method(:hunt_tick) { |*, **| raise NotImplementedError, 'not yet' }
      HuntingBuddy.register_plugin(raiser)

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(false)
    end

    it 'forwards positional and keyword arguments to each plugin' do
      seen = []
      2.times do
        plugin = Object.new
        plugin.define_singleton_method(:hunt_tick) { |who, counter:| seen << [who, counter] && nil }
        HuntingBuddy.register_plugin(plugin)
      end

      buddy.send(:break_requested?, :hunt_tick, buddy, counter: 7)

      expect(seen).to eq([[buddy, 7], [buddy, 7]])
    end

    it 'echoes the plugin class, hook and message for a raising plugin under $debug_mode_hunting' do
      $debug_mode_hunting = true
      raiser_class = Class.new { def hunt_tick(*, **) = raise(ArgumentError, 'bad tick') }
      stub_const('RaisingTickPlugin', raiser_class)
      HuntingBuddy.register_plugin(RaisingTickPlugin.new)
      allow(buddy).to receive(:echo)

      buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)

      expect(buddy).to have_received(:echo).with('Plugin RaisingTickPlugin error in hunt_tick: bad tick').once
    end

    it 'echoes nothing for a raising plugin without $debug_mode_hunting' do
      raiser = Object.new
      raiser.define_singleton_method(:hunt_tick) { |*, **| raise ArgumentError, 'bad tick' }
      HuntingBuddy.register_plugin(raiser)
      allow(buddy).to receive(:echo)

      buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)

      expect(buddy).not_to have_received(:echo)
    end

    it 'counts a plugin that recurses without end (SystemStackError) as not asking to stop, and still asks the rest' do
      runaway = Object.new
      runaway.define_singleton_method(:hunt_tick) { |*, **| raise SystemStackError, 'stack level too deep' }
      HuntingBuddy.register_plugin(runaway)
      plugin_returning(:break)

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(true)
    end

    it 'has notify_hook return nil, not the plugin results' do
      plugin_returning(:break)

      expect(buddy.send(:notify_hook, :hunt_tick, buddy, counter: 0)).to be_nil
    end

    it 'skips plugins that do not implement the hook, logging nothing even with $debug_mode_hunting' do
      $debug_mode_hunting = true
      HuntingBuddy.register_plugin(Object.new)
      allow(buddy).to receive(:echo)

      expect(buddy.send(:break_requested?, :hunt_tick, buddy, counter: 0)).to be(false)
      buddy.send(:notify_hook, :before_hunt, buddy, hunting_room: 1)
      expect(buddy).not_to have_received(:echo)
    end
  end

  # ===========================================================================
  # Keyword Arguments Forwarding
  # ===========================================================================

  describe 'keyword argument forwarding' do
    let(:buddy) { HuntingBuddy.allocate }

    after(:each) do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'fire_hook forwards keyword arguments to plugins' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:hunt_tick).and_return(true)
      allow(plugin).to receive(:hunt_tick).with(buddy, counter: 42).and_return(nil)
      HuntingBuddy.register_plugin(plugin)

      buddy.send(:fire_hook, :hunt_tick, buddy, counter: 42)

      expect(plugin).to have_received(:hunt_tick).with(buddy, counter: 42)
    end

    it 'notify_hook forwards keyword arguments to plugins' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:before_hunt).and_return(true)
      allow(plugin).to receive(:before_hunt).with(buddy, hunting_room: 9999)
      HuntingBuddy.register_plugin(plugin)

      buddy.send(:notify_hook, :before_hunt, buddy, hunting_room: 9999)

      expect(plugin).to have_received(:before_hunt).with(buddy, hunting_room: 9999)
    end

    it 'notify_hook forwards multiple keyword arguments' do
      plugin = double('plugin')
      allow(plugin).to receive(:respond_to?).with(:after_hunt).and_return(true)
      allow(plugin).to receive(:after_hunt).with(buddy, hunting_room: 100, counter: 300)
      HuntingBuddy.register_plugin(plugin)

      buddy.send(:notify_hook, :after_hunt, buddy, hunting_room: 100, counter: 300)

      expect(plugin).to have_received(:after_hunt).with(buddy, hunting_room: 100, counter: 300)
    end
  end

  # ===========================================================================
  # Existing Public API Preservation
  # ===========================================================================

  describe 'existing public API' do
    let(:buddy) { HuntingBuddy.allocate }

    describe '#stop_hunting' do
      it 'sets the @stop_hunting flag to true' do
        buddy.instance_variable_set(:@stop_hunting, false)

        buddy.stop_hunting

        expect(buddy.instance_variable_get(:@stop_hunting)).to be true
      end
    end

    describe '#next_hunt' do
      it 'sets the @next_hunt flag to true' do
        buddy.instance_variable_set(:@next_hunt, false)

        buddy.next_hunt

        expect(buddy.instance_variable_get(:@next_hunt)).to be true
      end
    end
  end

  # ===========================================================================
  # Room check: is the candidate hunting room empty?
  # ===========================================================================

  describe '#find_hunting_room? empty-room check' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:settings) do
      OpenStruct.new(
        custom_hunting_zones: {},
        hunting_buddies: [],
        hunting_nemesis: [],
        empty_hunting_room_messages: ['Is anyone hunting here?'],
        hunting_room_min_mana: 0,
        hunting_room_strict_mana: false,
        hunting_room_max_searches: 30
      )
    end

    # deliver: a server line reaches the Flags matchers as lich-5's
    # DRParser hands it on, object links removed.
    include GameLineFeed

    # Runs the room predicate hunting-buddy hands to find_empty_room, with
    # `say_echo` as the line the game sends back for our own empty-room say
    # and `heard` as anything else that arrives while we wait. `arrives`
    # (one name or a list) shows up in the room's player list after the say,
    # `arrives_in_search` during the SEARCH, both without a line naming them.
    # `heard_in_rt` and `arrives_in_rt` do the same while the SEARCH's
    # roundtime runs out, after it found someone hiding.
    def room_judged_empty?(say_echo:, heard: nil, avoid_buddies: false, pcs: [], group: [], search_finds: nil, heard_in_search: nil, arrives: nil,
                           arrives_in_search: nil, heard_in_rt: nil, arrives_in_rt: nil, reget_lines: nil)
      buddy.instance_variable_set(:@settings, settings)
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1] })
      buddy.instance_variable_set(:@escort_zones, {})
      buddy.instance_variable_set(:@hunting_buddies_max, 2)
      DRRoom.pcs = pcs
      DRRoom.group_members = group
      allow(DRC).to receive(:bput).with('search', any_args) do
        deliver(heard_in_search) if heard_in_search
        DRRoom.pcs = DRRoom.pcs + Array(arrives_in_search)
        'Roundtime: 3 sec.'
      end
      allow(buddy).to receive(:reget).and_return(reget_lines || (search_finds ? [search_finds, 'You search around for a moment.'].reverse : []))
      allow(buddy).to receive(:waitrt?) do
        deliver(heard_in_rt) if heard_in_rt
        DRRoom.pcs = DRRoom.pcs + Array(arrives_in_rt)
      end
      allow(buddy).to receive(:pause)
      allow(buddy).to receive(:fput) do |command|
        next unless command.start_with?('say ')

        deliver(say_echo)
        deliver(heard) if heard
        DRRoom.pcs = DRRoom.pcs + Array(arrives)
      end
      allow(DRCT).to receive(:find_empty_room) { |_rooms, _idle, predicate, *_rest| predicate.call(1) }

      buddy.find_hunting_room?(['rats'], 851, false, avoid_buddies)
    end

    context 'with a hunting buddy (Bob)' do
      let(:settings) do
        OpenStruct.new(custom_hunting_zones: {}, hunting_buddies: ['Bob'], hunting_nemesis: [],
                       empty_hunting_room_messages: ['Is anyone hunting here?'],
                       hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30)
      end
      let(:echo) { 'You say, "Is anyone hunting here?"' }

      it 'takes a room where a hidden buddy speaks up, by default' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice Bob, who is hiding.', heard_in_search: 'Bob says, "Here!"')).to be_truthy
      end

      it 'leaves a room where a hidden buddy is found, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, search_finds: 'You notice Bob, who is hiding.', heard_in_search: 'Bob says, "Here!"')).to be false
      end

      it 'takes a room where a buddy answers, by default' do
        expect(room_judged_empty?(say_echo: echo, heard: 'Bob says, "Come on in."')).to be true
      end

      it 'leaves a room where a buddy answers, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, heard: 'Bob says, "Come on in."', avoid_buddies: true)).to be false
      end

      it 'leaves a room a buddy walks into silently while it listens, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, arrives: 'Bob')).to be false
      end

      it 'takes a room a buddy walks into silently while it listens, by default' do
        expect(room_judged_empty?(say_echo: echo, arrives: 'Bob')).to be true
      end

      it 'is not put off by a grouped buddy\'s emote, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, pcs: ['Bob'], group: ['Bob'], heard: 'Bob nods.')).to be true
      end

      it 'takes a room where a grouped buddy speaks, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, pcs: ['Bob'], group: ['Bob'], heard: 'Bob says, "Here we go."')).to be true
      end

      it 'still leaves when an ungrouped buddy speaks alongside a grouped one, with avoid_buddies' do
        settings.hunting_buddies = %w[Bob Ann]
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, group: ['Bob'], heard: 'Ann says, "Mine."')).to be false
      end

      it 'does not read an ordinary word as a buddy named like it' do
        settings.hunting_buddies = ['Will']
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: 'The wind will not let up.')).to be true
      end

      it 'matches a buddy written in lower case in the yaml' do
        settings.hunting_buddies = ['bob']
        expect(room_judged_empty?(say_echo: echo, heard: 'Bob says, "Come on in."')).to be true
      end

      it 'ignores a blank entry in hunting_buddies' do
        settings.hunting_buddies = ['Bob', nil]
        expect { room_judged_empty?(say_echo: echo, heard: 'Bob says, "Come on in."') }.not_to raise_error
      end

      it 'takes a room where a grouped buddy written in lower case speaks, with avoid_buddies' do
        settings.hunting_buddies = ['bob']
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, pcs: ['Bob'], group: ['Bob'], heard: 'Bob says, "Here we go."')).to be true
      end

      it 'takes a room where SEARCH finds a grouped buddy hiding, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, group: ['Bob'],
                                  search_finds: 'You notice Bob, who is hiding.', heard_in_search: 'You notice Bob, who is hiding.')).to be true
      end

      it 'does not read a longer name as the buddy (word boundary)' do
        settings.hunting_buddies = ['Tim']
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: 'Timothy nods.')).to be true
      end

      it 'ignores a buddy named in an ESP thought or a logon, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: '<pushStream id="thoughts"/>Your mind hears Bob thinking, "hi"<popStream/>')).to be true
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: '<pushStream id="logons"/> * Bob joins the adventure.<popStream/>')).to be true
      end

      it 'ignores a blank string entry in hunting_buddies' do
        settings.hunting_buddies = ['', 'Bob']
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: 'A breeze blows in.')).to be true
      end

      it 'matches a buddy\'s name only as a whole word' do
        settings.hunting_buddies = ['Tim']
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, heard: '<prompt time="1792040467">&gt;</prompt>')).to be true
      end

      it 'still takes a room whose only other person is a buddy in your group, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, pcs: ['Bob'], group: ['Bob'])).to be true
      end

      # Someone else's quoted words naming the buddy are not the buddy.
      it 'leaves a room where a hidden stranger only says the buddy\'s name' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice the vague silhouette of Mallory.',
                                  heard_in_search: %(<preset id='speech'>Mallory says</preset>, "Bob will be along soon."))).to be false
      end

      it 'leaves a room where a hidden stranger only whispers the buddy\'s name' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice the vague silhouette of Mallory.',
                                  heard_in_search: %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "Bob is coming."))).to be false
      end

      it 'takes a room where a hidden buddy speaks up in a Saga preset line, by default' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice Bob, who is quite obviously attempting to remain hidden.',
                                  heard_in_search: %(<preset id='speech'><a exist="1" noun="Bob">Bob</a> says</preset>, "Here!"))).to be_truthy
      end

      it 'takes a room where SEARCH names the hidden buddy, by default' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice Bob, who is quite obviously attempting to remain hidden.',
                                  heard_in_search: 'You notice Bob, who is quite obviously attempting to remain hidden.')).to be_truthy
      end
    end

    # A hunting buddy makes a room acceptable whoever else is in it (unless
    # avoid_buddies), and that holds whenever the buddy comes into sight: at
    # the first look, during the SEARCH or during the listen. Here the buddy
    # and a stranger show up in the room's player list without a line naming
    # the buddy, so only the player list tells the room check he is there.
    context 'with a hunting buddy (Bob) and a stranger (Mallory) in the same room' do
      let(:settings) do
        OpenStruct.new(custom_hunting_zones: {}, hunting_buddies: ['Bob'], hunting_nemesis: [],
                       empty_hunting_room_messages: ['Is anyone hunting here?'],
                       hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30)
      end
      let(:echo) { 'You say, "Is anyone hunting here?"' }

      # A control: the first look took this room before the fix too.
      it 'takes the room when both are in sight at the first look, by default' do
        expect(room_judged_empty?(say_echo: echo, pcs: %w[Bob Mallory])).to be true
      end

      it 'takes the room when both show up while it listens, by default' do
        expect(room_judged_empty?(say_echo: echo, arrives: %w[Bob Mallory])).to be true
      end

      it 'takes the room when both show up while it listens, with hunting_buddies a plain lower-case name' do
        settings.hunting_buddies = 'bob'

        expect(room_judged_empty?(say_echo: echo, arrives: %w[Bob Mallory])).to be true
      end

      it 'takes the room when the stranger arrives, speaks, and the buddy shows up while it listens, by default' do
        expect(room_judged_empty?(say_echo: echo,
                                  heard: %(<popStream/><preset id='speech'><a exist="-10213507" noun="Mallory">Mallory</a> says</preset>, "Hello darkness, my old friend..."),
                                  arrives: %w[Bob Mallory])).to be true
      end

      it 'takes the room when the SEARCH finds the stranger hiding while the buddy comes into sight, by default' do
        expect(room_judged_empty?(say_echo: echo, arrives_in_search: ['Bob'],
                                  search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be true
      end

      # Controls: without a buddy in sight the stranger still makes the room
      # occupied, in the listen and after the SEARCH.
      it 'still leaves the room when only the stranger shows up while it listens' do
        expect(room_judged_empty?(say_echo: echo, arrives: ['Mallory'])).to be false
      end

      it 'still leaves the room when the SEARCH finds the stranger hiding and no buddy is in sight' do
        expect(room_judged_empty?(say_echo: echo, search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be false
      end

      it 'leaves the room when both show up while it listens, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, arrives: %w[Bob Mallory])).to be false
      end

      # The first look leaves a room with a nemesis in it, or more people than
      # hunting_buddies_max (2 here), before a buddy can welcome it; a buddy
      # who comes into sight later doesn't get round that either.
      it 'leaves the room when the buddy and a nemesis (Carl) show up while it listens' do
        settings.hunting_nemesis = ['Carl']

        expect(room_judged_empty?(say_echo: echo, arrives: %w[Bob Carl])).to be false
      end

      it 'leaves the room when the buddy and a nemesis (Carl) come into sight during the SEARCH' do
        settings.hunting_nemesis = ['Carl']

        expect(room_judged_empty?(say_echo: echo, arrives_in_search: %w[Bob Carl])).to be false
      end

      it 'leaves the room when the buddy shows up with more strangers than hunting_buddies_max while it listens' do
        expect(room_judged_empty?(say_echo: echo, arrives: %w[Bob Mallory Trent])).to be false
      end

      it 'leaves the room when the buddy comes into sight with more strangers than hunting_buddies_max during the SEARCH' do
        expect(room_judged_empty?(say_echo: echo, arrives_in_search: %w[Bob Mallory Trent])).to be false
      end

      it 'leaves the room when the stranger shows up while it listens beside a grouped buddy in sight, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, pcs: ['Bob'], group: ['Bob'], arrives: ['Mallory'])).to be false
      end

      it 'leaves the room when the SEARCH finds the stranger hiding while the buddy comes into sight, with avoid_buddies' do
        expect(room_judged_empty?(say_echo: echo, avoid_buddies: true, arrives_in_search: ['Bob'],
                                  search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be false
      end

      # Without avoid_buddies a buddy in sight doesn't welcome a room holding
      # more people than hunting_buddies_max (2 here), even when everyone
      # else is in your group.
      it 'leaves the room when the buddy shows up with more grouped people than hunting_buddies_max while it listens' do
        expect(room_judged_empty?(say_echo: echo, group: %w[Ann Cid], arrives: %w[Bob Ann Cid])).to be false
      end

      # In the game a player who walks in is named by a room line as well as
      # added to the player list, and that line marks the buddy as heard. A
      # heard buddy doesn't get round a nemesis in sight or the headcount
      # either. The arrival line is the game's own ("Banshee Mallory just
      # arrived."), with the buddy's name in place of the player's.
      context 'when the buddy walks in, named by his arrival line' do
        let(:arrival) { 'Banshee Bob just arrived.' }

        it 'takes the room when he walks in with a stranger while it listens, by default' do
          expect(room_judged_empty?(say_echo: echo, heard: arrival, arrives: %w[Bob Mallory])).to be true
        end

        it 'takes the room when the line names him without a title' do
          expect(room_judged_empty?(say_echo: echo, heard: 'Bob just arrived.', arrives: %w[Bob Mallory])).to be true
        end

        it 'leaves the room when he walks in with a nemesis (Carl) while it listens' do
          settings.hunting_nemesis = ['Carl']

          expect(room_judged_empty?(say_echo: echo, heard: arrival, arrives: %w[Bob Carl])).to be false
        end

        it 'leaves the room when he walks in with more strangers than hunting_buddies_max while it listens' do
          expect(room_judged_empty?(say_echo: echo, heard: arrival, arrives: %w[Bob Mallory Trent])).to be false
        end

        it 'leaves the room when he walks in with a nemesis (Carl) during a SEARCH that finds someone hiding' do
          settings.hunting_nemesis = ['Carl']

          expect(room_judged_empty?(say_echo: echo, heard_in_search: arrival, arrives_in_search: %w[Bob Carl],
                                    search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be false
        end

        it 'leaves the room when he walks in with more strangers than hunting_buddies_max during a SEARCH that finds someone hiding' do
          expect(room_judged_empty?(say_echo: echo, heard_in_search: arrival, arrives_in_search: %w[Bob Mallory Trent],
                                    search_finds: 'You notice Dave, who is quite obviously attempting to remain hidden.')).to be false
        end

        it 'leaves the room when he walks in with a nemesis (Carl) while the roundtime of a SEARCH that found someone hiding runs out' do
          settings.hunting_nemesis = ['Carl']

          expect(room_judged_empty?(say_echo: echo, heard_in_rt: arrival, arrives_in_rt: %w[Bob Carl],
                                    search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be false
        end

        it 'takes the room when he walks in alone while the roundtime of a SEARCH that found someone hiding runs out, by default' do
          expect(room_judged_empty?(say_echo: echo, heard_in_rt: arrival, arrives_in_rt: ['Bob'],
                                    search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be true
        end

        it 'takes the room when he walks in alone during a SEARCH that finds someone hiding, by default' do
          expect(room_judged_empty?(say_echo: echo, heard_in_search: arrival, arrives_in_search: ['Bob'],
                                    search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be true
        end
      end
    end

    # hunting_buddies_max caps how many people may be in sight (2 here), in
    # your group or not, at the first look and while it listens.
    context 'with more people in sight than hunting_buddies_max' do
      it 'leaves the room at the first look even when all of them are in your group' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', pcs: %w[Ann Bob Cid], group: %w[Ann Bob Cid])).to be false
      end

      it 'takes the room at the first look with exactly hunting_buddies_max of them, all in your group' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', pcs: %w[Ann Bob], group: %w[Ann Bob])).to be true
      end

      it 'leaves the room when all of them, in your group, show up while it listens' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', group: %w[Ann Bob Cid], arrives: %w[Ann Bob Cid])).to be false
      end

      it 'takes the room when exactly hunting_buddies_max of them, in your group, show up while it listens' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', group: %w[Ann Bob], arrives: %w[Ann Bob])).to be true
      end

      it 'leaves the room when all of them, in your group, come into sight during a SEARCH that finds someone hiding' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', group: %w[Ann Bob Cid], arrives_in_search: %w[Ann Bob Cid],
                                  search_finds: 'You notice Mallory, who is quite obviously attempting to remain hidden.')).to be false
      end
    end

    # A hunting nemesis in sight rules the room out at the first look, in
    # your group or not; one who comes into sight later does too.
    context 'with a hunting nemesis (Carl) in your group' do
      let(:settings) do
        OpenStruct.new(custom_hunting_zones: {}, hunting_buddies: [], hunting_nemesis: ['Carl'],
                       empty_hunting_room_messages: ['Is anyone hunting here?'],
                       hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30)
      end

      it 'leaves the room at the first look' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', pcs: ['Carl'], group: ['Carl'])).to be false
      end

      it 'leaves the room when he shows up while it listens' do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', group: ['Carl'], arrives: ['Carl'])).to be false
      end
    end

    # hunting_nemesis is read the way hunting_buddies is: DRRoom.pcs holds the
    # game's capitalised names, so the yaml's spelling must be brought to that
    # form, and a plain name (not a list) must not crash the room search.
    context 'with a hunting nemesis (Carl) and a hunting buddy (Bob)' do
      let(:settings) do
        OpenStruct.new(custom_hunting_zones: {}, hunting_buddies: ['Bob'], hunting_nemesis: ['Carl'],
                       empty_hunting_room_messages: ['Is anyone hunting here?'],
                       hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30)
      end
      let(:echo) { 'You say, "Is anyone hunting here?"' }

      # A control: the nemesis written as the game writes him was matched
      # before this fix too.
      it 'leaves a room Carl shares with Bob, written as the game writes him' do
        expect(room_judged_empty?(say_echo: echo, pcs: %w[Bob Carl])).to be false
      end

      it 'leaves a room Carl shares with Bob when the yaml writes him in lower case' do
        settings.hunting_nemesis = ['carl']

        expect(room_judged_empty?(say_echo: echo, pcs: %w[Bob Carl])).to be false
      end

      it 'leaves a room Carl shares with Bob when the yaml writes him with stray spaces' do
        settings.hunting_nemesis = [' Carl ']

        expect(room_judged_empty?(say_echo: echo, pcs: %w[Bob Carl])).to be false
      end

      it 'leaves a room Carl shares with Bob when the yaml gives him as a plain name, not a list' do
        settings.hunting_nemesis = 'carl'

        expect(room_judged_empty?(say_echo: echo, pcs: %w[Bob Carl])).to be false
      end

      it 'still takes an empty room when the yaml gives the nemesis as a plain name' do
        settings.hunting_nemesis = 'Carl'

        expect(room_judged_empty?(say_echo: echo)).to be true
      end

      it 'still takes a room Bob is in when Carl is elsewhere' do
        settings.hunting_nemesis = 'Carl'

        expect(room_judged_empty?(say_echo: echo, pcs: ['Bob'])).to be true
      end

      # lich-5's buddy pass (prefer_buddies) reads UserVars.hunting_nemesis
      # directly, so the stored list itself must be in the game's form.
      it 'stores the nemesis list in the game\'s form, without blank entries' do
        settings.hunting_nemesis = [' carl', nil, '', 'DAVE']

        room_judged_empty?(say_echo: echo)

        expect(UserVars.hunting_nemesis).to eq(%w[Carl Dave])
      end

      it 'stores a one-name list for a plain name' do
        settings.hunting_nemesis = 'carl'

        room_judged_empty?(say_echo: echo)

        expect(UserVars.hunting_nemesis).to eq(['Carl'])
      end

      # A control: an empty key was stored as an empty list before this fix too.
      it 'stores an empty list when hunting_nemesis is left empty' do
        settings.hunting_nemesis = nil

        room_judged_empty?(say_echo: echo)

        expect(UserVars.hunting_nemesis).to eq([])
      end
    end

    # Own echoes of the empty-room say: these must not mark the room occupied.
    # The preset lines are verbatim from a Saga-dialect capture (lich-5
    # spec/fixtures/streams/dr_saga_containers_speech.xml).
    [
      'You say, "Is anyone hunting here?"',
      'You politely say, "Is anyone hunting here?"',
      'You ask, "Is anyone hunting here?"',
      '  You say, "Is anyone hunting here?"',
      '>You say, "Is anyone hunting here?"',
      %(<prompt time="1792040467">&gt;</prompt>You say, "Is anyone hunting here?"),
      %(<prompt time="1792040467">&gt;</prompt><preset id='speech'>You politely say</preset>, "Hello."),
      %(<pushStream id="talk"/><preset id='speech'>You politely say</preset>, "Hello."),
      %(<popStream/><preset id='speech'>You politely say</preset>, "Hello."),
      %(<preset id='speech'>You say, "Is anyone hunting here?"</preset>)
    ].each do |echo|
      it "does not treat its own echo as someone else speaking: #{echo}" do
        expect(room_judged_empty?(say_echo: echo)).to be true
      end
    end

    # Someone else talking: the room is taken.
    [
      'Bob says, "I am."',
      'Bob politely says, "I am."',
      'Bob asks, "Who is there?"',
      'Bob exclaims, "Mine!"',
      'Bob says to you, "Go away."',
      'Someone says, "boo"',
      'Youngblood says, "This is my room."',
      'Bob asks you, "Who goes there?"',
      %(<prompt time="1792040467">&gt;</prompt>Bob says, "I am."),
      %(<prompt time="1792040467">&gt;</prompt><preset id='speech'><a exist="1" noun="Delphine">Delphine</a> politely says</preset>, "Hello."),
      %(<pushStream id="talk"/><preset id='speech'><a exist="-10700003" noun="Delphine">Delphine</a> politely says</preset>, "Hello."),
      %(<popStream/><preset id='speech'><a exist="-10700003" noun="Delphine">Delphine</a> politely says</preset>, "Hello.")
    ].each do |answer|
      it "leaves the room when someone else speaks: #{answer}" do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: answer)).to be false
      end
    end

    it 'does not treat a mention of saying, without a quote, as someone speaking' do
      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: 'Bob says nothing, then shrugs.')).to be true
    end

    it 'leaves the room on someone else speaking even when our own echo is a Saga preset line' do
      own = %(<preset id='speech'>You politely say</preset>, "Hello.")
      other = %(<preset id='speech'><a exist="-10700003" noun="Delphine">Delphine</a> politely says</preset>, "Hello.")

      expect(room_judged_empty?(say_echo: own, heard: other)).to be false
    end

    # Talk from elsewhere, or someone's quoted words, must not mark the room occupied:
    # ESP thoughts, whispers and other windows' lines (raw XML, as the flags see them).
    {
      'an ESP'               => ->(t) { %(<pushStream id="thoughts"/>[General][Mallory] "#{t}"<popStream/>) },
      'an ESP-to-you'        => ->(t) { %(<pushStream id="thoughts"/><preset id='thought'>Your mind hears Mallory thinking, </preset>"#{t}"<popStream/>) },
      'a whisper'            => ->(t) { %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{t}") },
      'a plain-text whisper' => ->(t) { %(Mallory whispers, "#{t}") }
    }.each do |shape, wrap|
      [
        'Everdusk Conclave says, "Donate to local orphans in need."',
        'You hear footsteps nearby.',
        'Someone snipes a arrow at a jeol moradu!',
        'Byd leaps from hiding and ambushes a jeol moradu!',
        'Byd begins to advance on a jeol moradu.',
        'Byd slices a jeol moradu.'
      ].each do |text|
        it "does not treat #{shape} line quoting #{text.inspect} as someone in the room" do
          expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: wrap.call(text))).to be true
        end
      end
    end

    it 'does not treat a familiar-window line as someone hunting in the room' do
      heard = '<pushStream id="familiar"/>Byd begins to advance on a jeol moradu.<popStream/>'
      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: heard)).to be true
    end

    # The game's own lines still mark the room occupied.
    [
      'You hear Brachius whisper something inaudible before he walks toward the alpine trail.',
      'Someone snipes a arrow at a jeol moradu!',
      'Byd leaps from hiding and ambushes a jeol moradu!',
      '<pushBold/>Byd begins to advance on a jeol moradu.<popBold/>',
      'Byd slices a jeol moradu.',
      %(Mallory says, "Byd says, "hi"")
    ].each do |line|
      it "leaves the room on the game line: #{line}" do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: line)).to be false
      end
    end

    # The "someone attacks a creature" check reads a capitalised word, an
    # attack verb and then a whole "a/an/some/his/her/their". A word that only
    # starts with one of those ("across", "are") is no attack.
    context 'with a line whose attack verb is followed by a word starting like an article' do
      # A room description reaches the room check after the SEARCH (logs show
      # one arriving in every room search), in either shape the game sends it.
      # The text is the Lich map's description of a room in a hunting zone
      # (Dilapidated Cabin, Tunnel): "Deep gouges are ..." reads as "Deep gouges a...".
      {
        'the room-description component' =>
          "<component id='room desc'>Deep gouges are cut in the walls, like scars in the stone, forming clean furrows " \
          'as though the tool used was slicing through clay instead of hard rock.  A ruddy stain, vaguely resembling ' \
          'a handprint, mars the surface alongside the gash.</component>',
        'the LOOK room description' =>
          %(<style id=""/><preset id='roomDesc'>Deep gouges are cut in the walls, like scars in the stone, forming clean ) +
            'furrows as though the tool used was slicing through clay instead of hard rock.  A ruddy stain, vaguely ' \
            'resembling a handprint, mars the surface alongside the gash.</preset>  '
      }.each do |shape, description|
        it "takes an empty room when #{shape} reads \"Deep gouges are cut in the walls\"" do
          expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard_in_search: description)).to be true
        end
      end

      # A creature's own movement, as a log shows it: "It sweeps across ...".
      it 'takes an empty room when a creature "sweeps across the area"' do
        tentacle = 'An immense, pallid white tentacle heavy with marine growths snakes through the opening.  ' \
                   'It sweeps across the area and flails around blindly.'

        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: tentacle)).to be true
      end

      # The boundary covers every article, not just "a": a word that starts like
      # "an" or "her" is no attack either. The first is the Lich map's description
      # of a room (an altar in the mud); the second a line from a log, with the
      # name replaced.
      {
        '"Deep gouges and claw scratches"' =>
          "<component id='room desc'>Shattered and broken, a large wooden altar lies desecrated and befouled here, " \
          'partially sunken into the thick mud.  Deep gouges and claw scratches mar the surface of the sacrilegious ' \
          'monument, likely torn asunder by the wicked hand of a sluagh.</component>',
        '"Mallory draws herself to full height"' =>
          'Mallory draws herself to full height, rallying her comrades with righteous confidence as she charges into ' \
          'battle like a star blazing through a midnight sky!'
      }.each do |opening, line|
        it "takes an empty room on #{opening}" do
          expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: line)).to be true
        end
      end

      # Someone else's attacks, verbatim from the combat window apart from the
      # name: the article is a whole word, so these still mean someone is hunting here.
      {
        'Mallory jabs a kertig greatsword' =>
          '<pushStream id="combat" />Mallory jabs a kertig greatsword with a tempered blade at a jeol moradu.  ' \
          'The greatsword lands a heavy strike that painfully mashes the right arm!  ',
        'Mallory gouges her fingers' =>
          '<pushStream id="combat" />Mallory gouges her fingers at a jeol moradu.  The fingers lands a good hit to its right leg!  '
      }.each do |opening, attack|
        it "still leaves the room on someone's attack: #{opening}" do
          expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: attack)).to be false
        end
      end
    end

    # "You hear ..." lines that say nothing about anyone being here. Each was
    # seen in a hunting room; the sanowret one (a crystal exhaling on its own)
    # is the one logs show turning down empty rooms. The sanowret line is in the
    # shape lich-5 hands to Flags: the crystal's object link removed.
    {
      'a sanowret crystal exhaling' =>
        'You hear in your mind a quiet recollection of wisdom.  Though you think that you could get more knowledge ' \
        'if you were to GAZE into the crystal, you come away from the experience with a further understanding of ' \
        'Arcana as the scintillating lights fade again.',
      'a creature padding in'       => 'You hear a low growl as a grizzled red leucro pads heavily into the area.',
      'a ringing in the ears'       => 'You hear a brief ringing in your ears.'
    }.each do |source, line|
      it "takes an empty room on the game line from #{source}: #{line[0, 60]}" do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: line)).to be true
      end
    end

    # The sanowret line as the game sends it, crystal link included. Every
    # supported lich-5 removes object links before Flags see a line
    # (DRParser.match_line, #1702), so it reads as the plain line above.
    it 'takes an empty room on the raw sanowret line, crystal link included' do
      raw_sanowret = 'You hear in your mind a quiet recollection of wisdom.  Though you think that you could get more ' \
                     'knowledge if you were to GAZE into the <a exist="39237803" noun="crystal">crystal</a>, you come ' \
                     'away from the experience with a further understanding of Arcana as the scintillating lights fade again.'

      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: raw_sanowret)).to be true
    end

    # Every other "You hear ..." line may be the only sign of someone hidden,
    # so it still turns the room down. The last three were seen in hunting
    # rooms; the first is a control.
    [
      'You hear footsteps nearby.',
      'You hear someone chanting.',
      'You hear the rustling of leaves nearby.',
      'You hear the wind rustling the leaves, or was that something else?'
    ].each do |line|
      it "still leaves the room on the uncatalogued line: #{line}" do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: line)).to be false
      end
    end

    # Composed near misses: each shares an opening with a skipped line but ends
    # differently, so the skip list can't widen to the opening alone without a
    # red spec.
    [
      'You hear a low growl nearby.',
      'You hear a low growl as something pads softly past you.',
      'You hear a brief rustle of cloth nearby.',
      'You hear in your mind a faint whisper.'
    ].each do |line|
      it "still leaves the room on a near miss of a skipped line: #{line}" do
        expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: line)).to be false
      end
    end

    it 'still leaves the room when a hidden-presence sentence shares the line with a creature padding in' do
      heard = 'You hear footsteps nearby.  A grizzled red leucro pads heavily into the area.'

      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: heard)).to be false
    end

    # Composed line: someone heard but unseen, whose words only describe a creature padding in.
    it 'still leaves the room when the creature padding in is inside quoted words after "You hear"' do
      heard = 'You hear Brachius whisper, "A grizzled red leucro pads heavily into the area."'

      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: heard)).to be false
    end

    it 'still leaves the room when someone speaks a line it would ignore' do
      heard = 'Bob says, "You hear a brief ringing in your ears."'

      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', heard: heard)).to be false
    end

    it 'does not take a SEARCH result quoted in an ESP thought as someone hiding' do
      reget = ['You search around for a moment.', '[General][Mallory] "You notice Byd, who is quite obviously attempting to remain hidden."']
      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', reget_lines: reget)).to be true
    end

    it 'still finds someone hiding when a later ESP thought mentions searching around' do
      reget = ['You search around for a moment.', 'You notice the vague silhouette of Mallory.', '[General][Bob] "You search around for ages."']
      expect(room_judged_empty?(say_echo: 'You say, "Is anyone hunting here?"', reget_lines: reget)).to be false
    end
  end

  # ===========================================================================
  # Room check: its Flags matchers live only as long as the room search
  # ===========================================================================
  #
  # Lich matches every registered Flags matcher against every game line. The
  # room check's matchers (one per buddy plus the six "someone is here"
  # patterns) are only read while the search runs, so they must be gone once
  # it ends, however it ends.

  describe '#search_rooms_for_hunting? room-check flags' do
    let(:buddy) { HuntingBuddy.allocate }

    # Runs the room search for buddy Bob in an empty room. find_empty_room
    # is the given block, called with the room predicate; the say for the
    # listen runs `on_say`.
    def search_for_room(on_say: nil, &find_empty_room)
      buddy.instance_variable_set(:@settings, OpenStruct.new(empty_hunting_room_messages: ['Is anyone hunting here?'],
                                                             hunting_room_min_mana: 0, hunting_room_strict_mana: false,
                                                             hunting_room_max_searches: 30))
      buddy.instance_variable_set(:@hunting_buddies_max, 2)
      UserVars.friends = ['Bob']
      UserVars.hunting_nemesis = []
      DRRoom.pcs = []
      DRRoom.group_members = []
      allow(DRC).to receive(:bput).with('search', any_args).and_return('Roundtime: 3 sec.')
      allow(buddy).to receive(:reget).and_return([])
      allow(buddy).to receive(:waitrt?)
      allow(buddy).to receive(:pause)
      allow(buddy).to receive(:fput) { |command| on_say&.call if command.start_with?('say ') }
      allow(DRCT).to receive(:find_empty_room) { |_rooms, _idle, predicate, *_rest| find_empty_room.call(predicate) }

      buddy.search_rooms_for_hunting?([1], 851, false, false)
    end

    # Every room-check flag still known to Flags, by value or by matcher.
    def room_check_flags
      (Flags.flags.keys + Flags.matchers.keys).uniq.select { |key| key.start_with?('hunting-buddy-room-check') }
    end

    it 'registers the room-check matchers while it judges a room and deletes them once it takes it' do
      registered = nil

      found = search_for_room(on_say: -> { registered = Flags.matchers.keys.sort }) { |predicate| predicate.call(1) }

      expect(registered).to eq(%w[hunting-buddy-room-check hunting-buddy-room-check-Bob])
      expect(found).to be true
      expect(room_check_flags).to eq([])
    end

    it 'deletes the room-check flags once it leaves a room someone speaks up in' do
      found = search_for_room(on_say: -> { Flags['hunting-buddy-room-check'] = true }) { |predicate| predicate.call(1) }

      expect(found).to be false
      expect(room_check_flags).to eq([])
    end

    it 'deletes the room-check flags when a stop ends the search mid-listen' do
      found = search_for_room(on_say: -> { buddy.stop_hunting }) { |predicate| predicate.call(1) }

      expect(found).to be false
      expect(room_check_flags).to eq([])
    end

    # A buddy in sight makes a room acceptable, but a stop that lands at the
    # same moment still ends the search: the room is not taken.
    context 'when a stop lands as a buddy and a stranger come into sight' do
      it 'ends the search without taking the room, in the listen' do
        found = search_for_room(on_say: lambda {
          DRRoom.pcs = %w[Bob Mallory]
          buddy.stop_hunting
        }) { |predicate| predicate.call(1) }

        expect(found).to be false
        expect(room_check_flags).to eq([])
      end

      it 'ends the search without taking the room, after the SEARCH' do
        found = search_for_room do |predicate|
          allow(DRC).to receive(:bput).with('search', any_args) do
            DRRoom.pcs = %w[Bob Mallory]
            buddy.stop_hunting
            'Roundtime: 3 sec.'
          end
          predicate.call(1)
        end

        expect(found).to be false
        expect(buddy).not_to have_received(:fput)
      end
    end

    it 'deletes the room-check flags when the search raises (hunting-buddy killed mid-search)' do
      expect do
        search_for_room do |predicate|
          predicate.call(1)
          raise(Interrupt, 'killed searching')
        end
      end.to raise_error(Interrupt)

      expect(room_check_flags).to eq([])
    end

    it 'deletes the flag of a buddy dropped from the friends list during the search' do
      search_for_room(on_say: -> { UserVars.friends = [] }) { |predicate| predicate.call(1) }

      expect(room_check_flags).to eq([])
    end

    it "keeps hunting-buddy's other flags, which the hunt still reads" do
      Flags.add('hunting-buddy-familiar-drag', /^Your .+ grabs ahold of you/)
      Flags.add('hunting-buddy-stop-to-burgle', /^A tingling on the back of your neck/)

      search_for_room { |predicate| predicate.call(1) }

      expect(Flags.matchers.keys).to contain_exactly('hunting-buddy-familiar-drag', 'hunting-buddy-stop-to-burgle')
    end
  end

  # ===========================================================================
  # 'during' scripts are stopped when hunting-buddy dies mid-hunt
  # ===========================================================================

  describe '.on_death' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:stopped) { [] }

    before do
      allow(DRC).to receive(:message)
      allow(buddy).to receive(:start_script)
      allow(buddy).to receive(:stop_script) { |name| stopped << name }
      allow(HuntingBuddy).to receive(:stop_script) { |name| stopped << name }
      allow(HuntingBuddy).to receive(:fput)
      allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: []))
      allow(DRCA).to receive(:release_cyclics)
      # Report every script as running, so only hunting-buddy's own record of
      # what it started decides what gets stopped.
      allow(Script).to receive(:running?).and_return(true)
    end

    after { HuntingBuddy.instance_variable_set(:@registered_plugins, []) }

    # A DRCT walk (walk_to by default) that is killed: it runs on_death the way
    # Lich does after a kill mid-walk (hunting-buddy's thread is gone, the walk
    # never returned) and raises.
    def killed_mid_walk(method = :walk_to)
      allow(DRCT).to receive(method) do
        HuntingBuddy.on_death(buddy)
        raise(Interrupt, 'killed walking')
      end
    end

    # A plugin whose hook walks with DRCT.walk_to, as a room-selecting plugin's
    # find_room, before_hunt and hunt_tick can.
    def walking_plugin(hook)
      plugin = Object.new
      plugin.define_singleton_method(hook) do |*, **|
        DRCT.walk_to(200)
        nil
      end
      HuntingBuddy.register_plugin(plugin)
    end

    it 'stops the during scripts of a hunt that is still running' do
      buddy.execute_nonblocking_actions(['tendme', 'performance fast'])

      HuntingBuddy.on_death(buddy)

      expect(stopped).to include('tendme', 'performance')
    end

    it 'does not stop during scripts again after the hunt already stopped them' do
      buddy.execute_nonblocking_actions(['performance fast'])
      buddy.stop_actions(['performance fast'])
      stopped.clear

      HuntingBuddy.on_death(buddy)

      expect(stopped).to eq([])
    end

    it 'stops a during script that hunting-buddy was killed while starting' do
      # The kill lands inside start_script, after the script exists but before
      # start_script returns.
      allow(buddy).to receive(:start_script) { |name, _args| raise(Interrupt, "killed starting #{name}") }

      expect { buddy.execute_nonblocking_actions(['tendme']) }.to raise_error(Interrupt)
      HuntingBuddy.on_death(buddy)

      expect(stopped).to include('tendme')
    end

    # on_death stops only a combat-trainer that
    # a hunt of this run started. It used to stop any combat-trainer that was
    # running, including one started by hand before hunting-buddy, or while
    # it walked between hunts.
    it 'leaves a running combat-trainer alone and cleans up when hunting-buddy died while starting up' do
      Flags.add('hunting-buddy-room-check', /x/)

      expect { HuntingBuddy.on_death(nil) }.not_to raise_error

      expect(stopped).to eq([])
      expect(Flags.flags.keys).not_to include('hunting-buddy-room-check')
    end

    it 'leaves a running combat-trainer alone when no hunt of this run started one' do
      HuntingBuddy.on_death(buddy)

      expect(stopped).not_to include('combat-trainer')
    end

    it "does not stop combat-trainer when this run's copy has already exited" do
      buddy.instance_variable_set(:@combat_trainer_started, true)
      allow(Script).to receive(:running?).with('combat-trainer').and_return(false)

      HuntingBuddy.on_death(buddy)

      expect(stopped).not_to include('combat-trainer')
    end

    # The script clears $HUNTING_BUDDY when it ends and before the next run
    # starts, so on_death no longer sees an earlier run's instance;
    # if the same instance reaches it again anyway, its mark must not stop a
    # combat-trainer started since (by hand, here).
    it "stops this run's combat-trainer once, not again when the same instance reaches on_death later" do
      buddy.instance_variable_set(:@combat_trainer_started, true)
      HuntingBuddy.on_death(buddy) # this run's own death
      expect(stopped).to eq(['combat-trainer'])
      stopped.clear

      HuntingBuddy.on_death(buddy) # the same instance, again

      expect(stopped).not_to include('combat-trainer')
    end

    context 'with a hunt of this run' do
      let(:combat_trainer) do
        Class.new do
          attr_reader :stopped

          def running = !@stopped
          def stop = (@stopped = true)
        end.new
      end

      before do
        buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
        buddy.instance_variable_set(:@stop_on_familiar_drag, false)
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
        allow(DRC).to receive(:verify_script).and_return(true)
        allow(DRC).to receive(:retreat)
        allow(DRStats).to receive(:health).and_return(100)
        allow(buddy).to receive_messages(fput: nil, encumbered?: false, clear: nil, pause: nil)
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer }
      end

      after { $COMBAT_TRAINER = nil }

      it 'stops the combat-trainer the hunt started when hunting-buddy is killed partway through the hunt' do
        allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
        killed_mid_hunt = Object.new
        killed_mid_hunt.define_singleton_method(:hunt_tick) { |_buddy, counter:| raise(Interrupt, 'killed') if counter == 3 }
        HuntingBuddy.register_plugin(killed_mid_hunt)
        expect { buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30)) }.to raise_error(Interrupt)

        HuntingBuddy.on_death(buddy)

        expect(stopped).to eq(['combat-trainer'])
      ensure
        HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      end

      # go2 is never stopped by name: DRCT.walk_to starts it as the walking
      # script's child (Script.start_child), so Lich stops it with
      # hunting-buddy, and a go2 started by hand or by another script is not
      # hunting-buddy's to stop.
      it 'stops the combat-trainer, and leaves go2 to Lich, when hunting-buddy is killed while a hunt_tick plugin walks to another hunting room' do
        allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
        walking_plugin(:hunt_tick)
        killed_mid_walk

        expect { buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30)) }.to raise_error(Interrupt)

        expect(stopped).to eq(['combat-trainer'])
      end

      it 'stops the combat-trainer, and leaves go2 to Lich, when hunting-buddy is killed walking back to the hunting room after a familiar drag' do
        allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
        allow(buddy).to receive_messages(pause_script: nil, unpause_script: nil)
        drags = Object.new
        drags.define_singleton_method(:hunt_tick) do |_buddy, counter:|
          Flags['hunting-buddy-familiar-drag'] = true if counter == 1
          nil
        end
        HuntingBuddy.register_plugin(drags)
        killed_mid_walk

        expect { buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30)) }.to raise_error(Interrupt)

        expect(DRCT).to have_received(:walk_to).with(100)
        expect(stopped).to eq(['combat-trainer'])
      end

      it 'stops the combat-trainer when hunting-buddy is killed inside start_script, once the script exists' do
        allow(Script).to receive(:running?).with('combat-trainer').and_return(false)
        allow(buddy).to receive(:start_script) do
          allow(Script).to receive(:running?).with('combat-trainer').and_return(true)
          raise(Interrupt, 'killed starting combat-trainer')
        end
        expect { buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30)) }.to raise_error(Interrupt)

        HuntingBuddy.on_death(buddy)

        expect(stopped).to eq(['combat-trainer'])
      end

      it "stops the hunt's combat-trainer that was still running 10 s after the end-of-hunt kill" do
        allow(combat_trainer).to receive(:running).and_return(true) # ignores stop
        allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
        allow(buddy).to receive(:stop_script) # and Lich's kill does not end it
        ends_on_first_tick = Object.new
        ends_on_first_tick.define_singleton_method(:hunt_tick) { |*, **| :break }
        HuntingBuddy.register_plugin(ends_on_first_tick)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        HuntingBuddy.on_death(buddy)

        expect(stopped).to eq(['combat-trainer'])
      ensure
        HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      end

      it "leaves alone a combat-trainer started by hand after the hunt's own had exited" do
        started_by_hand = false
        allow(Script).to receive(:running?).with('combat-trainer') { started_by_hand || $COMBAT_TRAINER&.running || false }
        ends_on_first_tick = Object.new
        ends_on_first_tick.define_singleton_method(:hunt_tick) { |*, **| :break }
        HuntingBuddy.register_plugin(ends_on_first_tick)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))
        started_by_hand = true

        HuntingBuddy.on_death(buddy)

        expect(combat_trainer.stopped).to be(true)
        expect(stopped).not_to include('combat-trainer')
      ensure
        HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      end
    end

    # killed during a blocking script.
    # The blocking script is hunting-buddy's child (Script.start_child), and
    # Lich stops a dying script's children itself before before_dying runs
    # (lich-5 v5.25.1 script.rb __stop_children, covered by lich-5's
    # script_lifecycle_spec), so on_death has nothing more to stop for it:
    # it stops neither the blocking script by name nor a go2.
    it 'is killed during a blocking script it started as its child, and stops nothing else for it' do
      child = double('Script')
      allow(buddy).to receive(:pause)
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(Script).to receive(:start_child).with('bescort', 'ship_area exit').and_return(child)
      allow(child).to receive(:running?) do
        HuntingBuddy.on_death(buddy) # Lich has stopped the child; before_dying runs
        raise(Interrupt, 'killed waiting on bescort')
      end

      expect { buddy.run_blocking_script('bescort', %w[ship_area exit]) }.to raise_error(Interrupt)

      expect(Script).to have_received(:start_child).with('bescort', 'ship_area exit')
      expect(stopped).to eq([])
    end

    it 'gives plugins their cleanup hook' do
      plugin = Object.new
      seen = []
      plugin.define_singleton_method(:cleanup) { |b| seen << b }
      HuntingBuddy.register_plugin(plugin)

      HuntingBuddy.on_death(buddy)

      expect(seen).to eq([buddy])
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    # ;hunting-buddy back reads its settings with the suffix
    # (get_settings(['back']), which layers Mallory-back.yaml over the setup
    # file), and every hunt ends with release_cyclics(@settings.cyclic_no_release).
    # on_death used to read get_settings with no suffix, so a cyclic that only
    # the suffix file spares was released when hunting-buddy was killed or
    # exited, though each hunt's end kept it.
    context "with the run's own settings, read with its hunting file suffix" do
      it 'spares the cyclics the suffix file lists, not the setup file\'s' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(cyclic_no_release: ['Ghost Shroud']))
        allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: []))

        HuntingBuddy.on_death(buddy)

        expect(DRCA).to have_received(:release_cyclics).with(['Ghost Shroud']).once
      end

      it 'releases a cyclic the setup file spares when the suffix file lists none' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(cyclic_no_release: []))
        allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: ['Ghost Shroud']))

        HuntingBuddy.on_death(buddy)

        expect(DRCA).to have_received(:release_cyclics).with([]).once
      end

      # Lich hands a key written with nothing after it (cyclic_no_release:
      # alone) over as [], filled from base-empty.yaml, and its NilClass
      # answers include? with nil, so a nil list never raised in game. on_death
      # passes the list through Array() anyway; this pins that a nil still
      # releases every cyclic and leaves the flag and plugin cleanup to run.
      it 'releases every cyclic and still cleans up when the key is left empty' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(cyclic_no_release: nil))
        allow(DRCA).to receive(:release_cyclics) { |spared| spared.include?('Ghost Shroud') }
        Flags.add('hunting-buddy-room-check', /x/)
        plugin = Object.new
        seen = []
        plugin.define_singleton_method(:cleanup) { |b| seen << b }
        HuntingBuddy.register_plugin(plugin)

        expect { HuntingBuddy.on_death(buddy) }.not_to raise_error

        expect(DRCA).to have_received(:release_cyclics).with([]).once
        expect(Flags.flags.keys).not_to include('hunting-buddy-room-check')
        expect(seen).to eq([buddy])
      end
    end

    context 'without settings of the run yet' do
      it 'spares the setup file\'s cyclics when hunting-buddy died inside #initialize before reading its settings' do
        partly_built = HuntingBuddy.allocate # @settings not set yet
        allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: ['Rite of Contrition']))

        HuntingBuddy.on_death(partly_built)

        expect(DRCA).to have_received(:release_cyclics).with(['Rite of Contrition']).once
      end

      it 'spares the setup file\'s cyclics when hunting-buddy died before #initialize started' do
        allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: ['Rite of Contrition']))

        HuntingBuddy.on_death(nil)

        expect(DRCA).to have_received(:release_cyclics).with(['Rite of Contrition']).once
      end

      it 'releases every cyclic when the setup file leaves the key empty before #initialize started' do
        allow(HuntingBuddy).to receive(:get_settings).and_return(OpenStruct.new(cyclic_no_release: nil))

        HuntingBuddy.on_death(nil)

        expect(DRCA).to have_received(:release_cyclics).with([]).once
      end
    end
  end

  # ===========================================================================
  # The script's entry: $HUNTING_BUDDY
  # ===========================================================================
  #
  # a fleet manager, a messaging bus and
  # coordinator stop a hunt with $HUNTING_BUDDY.stop_hunting while
  # hunting-buddy is running. The script used to set $HUNTING_BUDDY only once
  # HuntingBuddy.new had returned and never cleared it, so a stop sent while
  # a run was starting up (its plugins loading, its settings read) landed on
  # the previous run's instance and was lost, and a run that died starting up
  # handed that old instance to on_death. #initialize now publishes itself
  # first and then loads the plugins, so from then on a stop reaches this run.
  # These examples run the real entry code and the real #initialize; the
  # plugin glob is stubbed, and #main too except in the one example that runs
  # it after a stop.
  describe "the script's entry: $HUNTING_BUDDY" do
    let(:previous_run) { HuntingBuddy.allocate }
    let(:dying_blocks) { [] }
    let(:built) { [] }
    let(:on_death_got) { [] }

    # A stop as a fleet manager sends one:
    # only while hunting-buddy is running and the handle is set.
    def manager_stop
      $HUNTING_BUDDY.stop_hunting if Script.running?('hunting-buddy') && $HUNTING_BUDDY
    end

    # Calls the block each time #initialize reads settings (twice here: the
    # character's, then the setup file's hunting_info), as a stop arriving
    # while it reads them would.
    def on_each_settings_read(&block)
      allow_any_instance_of(HuntingBuddy).to receive(:get_settings).and_wrap_original do |original, *args|
        block.call
        original.call(*args)
      end
    end

    # Runs the before_dying blocks the entry registered, as Lich does when the
    # script ends.
    def run_before_dying
      dying_blocks.each(&:call)
    end

    before do
      # Stubbed on main (where run_lic_entry evaluates the entry), not on
      # Script.at_exit: another spec replaces the top-level before_dying.
      allow(TOPLEVEL_BINDING.receiver).to(receive(:before_dying)) { |&block| dying_blocks << block }
      allow(Script).to receive(:running?) { |name| name == 'hunting-buddy' }
      allow(HuntingBuddy).to receive(:load_plugins)
      allow(HuntingBuddy).to receive(:on_death).and_wrap_original do |original, buddy|
        on_death_got << buddy
        original.call(buddy)
      end
      allow(HuntingBuddy).to receive(:fput)
      allow(DRCA).to receive(:release_cyclics)
      allow(HuntingBuddy).to receive(:new).and_wrap_original do |original|
        original.call.tap do |buddy|
          built << buddy
          allow(buddy).to receive(:main)
        end
      end
      $parse_args_model = true
      $script_vars = ['']
      $test_settings = OpenStruct.new(hometown: 'Crossing', hunting_info: [], cyclic_no_release: [])
      $test_data = { town: { 'Crossing' => {} }, hunting: OpenStruct.new(escort_zones: {}, hunting_zones: {}) }
      $HUNTING_BUDDY = previous_run # left set by the run before
    end

    after do
      $HUNTING_BUDDY = nil
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'leaves this run in $HUNTING_BUDDY while it hunts and clears it when the script ends' do
      seen_by_main = nil
      allow(HuntingBuddy).to receive(:new).and_wrap_original do |original|
        original.call.tap do |buddy|
          built << buddy
          allow(buddy).to receive(:main) { seen_by_main = $HUNTING_BUDDY }
        end
      end

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(built.size).to eq(1)
      expect(seen_by_main).to equal(built.first)
      run_before_dying
      expect(on_death_got).to eq([built.first])
      expect($HUNTING_BUDDY).to be_nil
    end

    it 'gives a stop sent while the plugins load to this run, not the previous run' do
      handles = []
      allow(HuntingBuddy).to receive(:load_plugins) do
        handles << $HUNTING_BUDDY
        manager_stop
      end

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(handles.size).to eq(1)
      expect(handles.first).to equal(built.first)
      expect(previous_run.instance_variable_get(:@stop_hunting)).to be_nil
      expect(built.first.instance_variable_get(:@stop_hunting)).to be(true)
    end

    it 'gives a stop sent while #initialize reads settings to this run, not to the previous run' do
      handles = []
      sent = false
      on_each_settings_read do
        handles << $HUNTING_BUDDY
        next if sent

        sent = true
        manager_stop
      end

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(handles.size).to eq(2)
      expect(handles).to all(equal(built.first))
      expect(previous_run.instance_variable_get(:@stop_hunting)).to be_nil
      expect(built.first.instance_variable_get(:@stop_hunting)).to be(true)
    end

    it 'runs the real #main after a stop sent while #initialize reads settings: no rope check or restock, the stop line, the first hunt\'s after scripts, then the safe room' do
      events = []
      $test_settings = OpenStruct.new(hometown: 'Crossing', cyclic_no_release: [], sell_loot_skip_bank: false, safe_room: 851,
                                      hunting_info: [{ :zone => 'rats', 'during' => ['tendme'], 'after' => ['wrapup x'] }])
      allow(HuntingBuddy).to receive(:new).and_wrap_original do |original|
        original.call.tap do |buddy|
          built << buddy
          allow(buddy).to receive(:check_bundling_rope) { events << [:bundling_rope] }
          allow(buddy).to receive(:find_hunting_room?) { events << [:find_room] && true }
          allow(buddy).to receive(:hunt) { events << [:hunt] }
          allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
        end
      end
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRCT).to receive(:walk_to) { |room| events << [:walk_to, room] }
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      sent = false
      on_each_settings_read do
        next if sent

        sent = true
        manager_stop
      end

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(events).to eq([
                             [:message, '***STATUS*** Stopping all hunting because manual intervention'],
                             [:message, '***STATUS*** STOP tendme'],
                             [:message, '***STATUS*** EXECUTE wrapup x'],
                             [:run, 'wrapup', ['x']],
                             [:message, '***STATUS*** Returning to safe room: 851'],
                             [:walk_to, 851]
                           ])
    end

    # The plugins load inside #initialize now, so only the line order there
    # keeps them ahead of the settings reads and of after_initialize: a plugin
    # loaded after the hook would miss it for the whole run (a relocating plugin
    # sets its bus up there). The real load_plugins reads a plugin file from a
    # tmpdir, as it would from scripts/custom.
    it 'loads the plugins before it reads settings, so a plugin file gets after_initialize with this run' do
      dir = Dir.mktmpdir('hunting-buddy-plugins')
      File.write(File.join(dir, 'hunting-buddy-plugin-x.rb'), <<~PLUGIN)
        plugin = Object.new
        plugin.define_singleton_method(:after_initialize) { |buddy| $hb_entry_events << [:after_initialize, buddy] }
        HuntingBuddy.register_plugin(plugin)
        $hb_entry_events << [:plugin_loaded]
      PLUGIN
      $hb_entry_events = []
      allow(HuntingBuddy).to(receive(:load_plugins).and_wrap_original { |original, *| original.call(dir) })
      on_each_settings_read { $hb_entry_events << [:settings_read] }

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(built.size).to eq(1)
      expect($hb_entry_events).to eq([[:plugin_loaded], [:settings_read], [:settings_read], [:after_initialize, built.first]])
    ensure
      FileUtils.remove_entry(dir) if dir
      $hb_entry_events = nil
    end

    it "gives a stop sent from a plugin's after_initialize hook to this run" do
      plugin = Object.new
      plugin.define_singleton_method(:after_initialize) { |_buddy| $HUNTING_BUDDY.stop_hunting }
      HuntingBuddy.register_plugin(plugin)

      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')

      expect(previous_run.instance_variable_get(:@stop_hunting)).to be_nil
      expect(built.first.instance_variable_get(:@stop_hunting)).to be(true)
    end

    it 'hands on_death nil, not the previous run, when the script dies before #initialize starts' do
      previous_run.instance_variable_set(:@combat_trainer_started, true) # a mark the old run left
      allow(HuntingBuddy).to receive(:new).and_raise(Interrupt, 'killed before #initialize')

      expect { run_lic_entry('hunting-buddy.lic', 'HuntingBuddy') }.to raise_error(Interrupt)
      run_before_dying

      expect(on_death_got).to eq([nil])
      expect($HUNTING_BUDDY).to be_nil
    end

    it 'hands on_death this run, not the previous run, when the script dies while its plugins load' do
      previous_run.instance_variable_set(:@combat_trainer_started, true) # a mark the old run left
      allow(HuntingBuddy).to receive(:load_plugins).and_raise(Interrupt, 'killed while loading plugins')

      expect { run_lic_entry('hunting-buddy.lic', 'HuntingBuddy') }.to raise_error(Interrupt)
      run_before_dying

      expect(on_death_got.size).to eq(1)
      expect(on_death_got.first).to be_a(HuntingBuddy)
      expect(on_death_got.first).not_to equal(previous_run)
      expect($HUNTING_BUDDY).to be_nil
    end

    it 'keeps this run in $HUNTING_BUDDY while on_death runs, so a stop sent during the cleanup still finds it' do
      handle_during_on_death = []
      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')
      allow(HuntingBuddy).to receive(:on_death) { handle_during_on_death << $HUNTING_BUDDY }

      run_before_dying

      expect(handle_during_on_death.size).to eq(1)
      expect(handle_during_on_death.first).to equal(built.first)
      expect($HUNTING_BUDDY).to be_nil
    end

    it 'leaves the handle alone when another run (started with ;force) published itself while this one was dying' do
      other_run = HuntingBuddy.allocate
      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')
      allow(HuntingBuddy).to receive(:on_death) { $HUNTING_BUDDY = other_run }

      run_before_dying

      expect($HUNTING_BUDDY).to equal(other_run)
    end

    it 'hands on_death this run, partly built, when the script dies inside #initialize, and clears the handle' do
      on_each_settings_read { raise Interrupt, 'killed while reading settings' }

      expect { run_lic_entry('hunting-buddy.lic', 'HuntingBuddy') }.to raise_error(Interrupt)
      run_before_dying

      expect(on_death_got.size).to eq(1)
      expect(on_death_got.first).to be_a(HuntingBuddy)
      expect(on_death_got.first).not_to equal(previous_run)
      expect($HUNTING_BUDDY).to be_nil
    end

    # The real #initialize reads the run's settings with the suffix typed
    # (;hunting-buddy back); the cleanup Lich runs when the script ends must
    # spare the cyclics those settings list, as the end of each hunt does.
    context 'with a hunting file suffix typed (;hunting-buddy back)' do
      it "spares the cyclics the suffix file lists when the script ends, not the setup file's" do
        $script_vars = %w[back back]
        $test_settings = OpenStruct.new(hometown: 'Crossing', hunting_info: [], cyclic_no_release: [])
        back_settings = OpenStruct.new(hometown: 'Crossing', hunting_info: [], cyclic_no_release: ['Ghost Shroud'])
        allow_any_instance_of(HuntingBuddy).to receive(:get_settings) do |_buddy, args|
          args == ['back'] ? back_settings : $test_settings
        end

        run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')
        run_before_dying

        expect(built.first.settings).to equal(back_settings)
        expect(DRCA).to have_received(:release_cyclics).with(['Ghost Shroud']).once
      end
    end

    it 'clears the handle even when on_death raises' do
      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')
      allow(HuntingBuddy).to receive(:on_death).and_raise(RuntimeError, 'cleanup failed')

      expect { run_before_dying }.to raise_error(RuntimeError, 'cleanup failed')
      expect($HUNTING_BUDDY).to be_nil
    end

    it 'leaves a stop sent after the script has ended with no instance to land on' do
      run_lic_entry('hunting-buddy.lic', 'HuntingBuddy')
      run_before_dying
      allow(Script).to receive(:running?).and_return(false)

      manager_stop

      expect($HUNTING_BUDDY).to be_nil
      expect(built.first.instance_variable_get(:@stop_hunting)).to be_nil
    end
  end

  # ===========================================================================
  # initialize: each hunt's combat-trainer args
  # ===========================================================================
  #
  # A hunting_info entry's `args:` may be written as a YAML list
  # (`args: [d0, back]`) or as a plain value (`args: d0`). Lich's start_script
  # joins the list it is given (`cli_vars.join(' ')`), and a hunt from another
  # hunting file gets that file's suffix added so combat-trainer reads the
  # same file.

  describe "#initialize and each hunt's combat-trainer args" do
    # Builds the run as the script's entry does: the real #initialize, with
    # the character's hunting_info and what was typed after ;hunting-buddy.
    def build_run(hunting_info, typed: '')
      $parse_args_model = true
      $script_vars = [typed, *typed.split]
      $test_settings = OpenStruct.new(hometown: 'Crossing', hunting_info: hunting_info)
      $test_data = { town: { 'Crossing' => {} }, hunting: OpenStruct.new(escort_zones: {}, hunting_zones: {}) }
      HuntingBuddy.new
    end

    before { allow(HuntingBuddy).to receive(:load_plugins) }

    after do
      $HUNTING_BUDDY = nil
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    context 'with a plain `args: d0` in the setup file' do
      it 'makes the args a one-item list' do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => 'd0' }])

        expect(run.hunting_info.first['args']).to eq(['d0'])
      end

      it "starts combat-trainer with 'd0' instead of raising at hunt start, when it already stands in the hunting room" do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => 'd0' }])
        plan = HuntingBuddy::HuntPlan.from_info(run.hunting_info.first, run.settings)
        started = []
        # Lich's own start_script body: Script.start(name, cli_vars.join(' '), flags).
        allow(run).to receive(:start_script) { |name, cli_vars = [], _flags = {}| started << [name, cli_vars.join(' ')] }

        run.send(:start_combat_trainer, plan.args)

        expect(started).to eq([['combat-trainer', 'd0']])
      end

      it "splits `args: d0 r2` into its words, as Lich splits a script's argument line" do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => 'd0 r2' }])

        expect(run.hunting_info.first['args']).to eq(['d0', 'r2'])
      end
    end

    context "with a plain `args: d0` in a hunting file named on the command line (';hunting-buddy back')" do
      it "adds the file's suffix as its own arg, not glued onto d0 as 'd0back'" do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => 'd0' }], typed: 'back')

        expect(run.hunting_info.first['args']).to eq(['d0', 'back'])
      end

      it 'does not add the suffix a second time when the plain value already names it' do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => 'd0 back' }], typed: 'back')

        expect(run.hunting_info.first['args']).to eq(['d0', 'back'])
      end
    end

    context 'with args written as a list' do
      it "adds a hunting file's suffix once" do
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => ['d0'] },
                         { :zone => 'rats', :duration => 30, 'args' => ['d0', 'back'] }], typed: 'back')

        expect(run.hunting_info.map { |info| info['args'] }).to eq([['d0', 'back'], ['d0', 'back']])
      end

      it "builds a new list, leaving the settings' own list as the file wrote it" do
        file_args = ['d0']
        run = build_run([{ :zone => 'rats', :duration => 30, 'args' => file_args }], typed: 'back')

        expect(run.hunting_info.first['args']).to eq(['d0', 'back'])
        expect(file_args).to eq(['d0'])
      end
    end

    context 'without args' do
      it 'gives a setup-file hunt an empty list and a hunting-file hunt just the suffix' do
        setup_run = build_run([{ :zone => 'rats', :duration => 30 }])
        file_run = build_run([{ :zone => 'rats', :duration => 30 }], typed: 'back')

        expect(setup_run.hunting_info.first['args']).to eq([])
        expect(file_run.hunting_info.first['args']).to eq(['back'])
      end
    end
  end

  # ===========================================================================
  # hunt: plugin lifecycle hooks and the stop reason
  # ===========================================================================

  describe '#hunt lifecycle' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:calls) { [] }

    # Stand-in for combat-trainer's $COMBAT_TRAINER: running until stopped.
    let(:combat_trainer) do
      Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end.new
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      # A live combat-trainer: its script runs exactly while the handle reports
      # running, as at the normal end of start_combat.
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer }
      bound_hunt_loop(buddy)
      allow(buddy).to receive(:fput)
      allow(buddy).to receive(:encumbered?).and_return(false)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    def register(plugin_class)
      HuntingBuddy.register_plugin(plugin_class.new(calls))
    end

    # hunt_tick is a break hook (the same rule as combat-trainer's combat_tick): every plugin
    # sees every tick and any :break ends the hunt. Under first-non-nil
    # dispatch an earlier plugin returning false hid the later one entirely:
    # it never ran, so a relocating plugin neither relocated on a next_hunt
    # nor ended the hunt.
    it "still runs a later hunt_tick plugin every tick, and ends the hunt on its :break, when an earlier one returns false" do
      bound_hunt_loop(buddy, on_pause: ->(clock) { buddy.next_hunt if clock.ticks == 1 })
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(_buddy, counter:)
          @calls << [:first, counter]
          false
        end
      end)
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(buddy, counter:)
          @calls << [:second, counter]
          if buddy.instance_variable_get(:@next_hunt)
            buddy.instance_variable_set(:@next_hunt, false)
            @calls << [:relocate, counter]
          end
          :break if counter == 2
        end
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:first, 0], [:second, 0], [:first, 1], [:second, 1], [:relocate, 1], [:first, 2], [:second, 2]])
      expect(buddy.hunt_stop_reason).to be_nil
    end

    it 'runs every hunt_tick plugin on the tick an earlier one returns :break' do
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def hunt_tick(_buddy, counter:) = (@calls << [:first, counter]) && :break
      end)
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(_buddy, counter:)
          @calls << [:second, counter]
          :continue
        end
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:first, 0], [:second, 0]])
      expect(buddy.hunt_stop_reason).to be_nil
    end

    it 'turns room descriptions off for the hunt and back on after, from the plan' do
      sent = []
      allow(buddy).to receive(:fput) { |command| sent << command }
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def hunt_tick(*) = :break
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, disable_room_descriptions: true))

      expect(sent).to include('flag description off', 'flag description on')
      expect(buddy.instance_variable_get(:@disable_room_descriptions)).to be true
    end

    it 'fires after_hunt with counter 0 when a before_hunt plugin calls the hunt off' do
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def before_hunt(buddy, hunting_room:) = (@calls << [:before_hunt, hunting_room]) && buddy.stop_hunting
        def after_hunt(_buddy, hunting_room:, counter:) = @calls << [:after_hunt, hunting_room, counter]
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:before_hunt, 100], [:after_hunt, 100, 0]])
      expect(buddy).not_to have_received(:start_script)
    end

    # A next_hunt called while the hunt was being set up used to
    # be left for the first hunt_tick, so combat-trainer was started only to
    # be stopped on tick 0 as manual intervention. It now calls the hunt off
    # before combat-trainer starts, as stop_hunting does, keeping
    # before_hunt/after_hunt paired (a find_room plugin's room claim is
    # released in after_hunt), and is used up.
    it 'skips the hunt without starting combat-trainer when next_hunt was called during its setup' do
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def before_hunt(_buddy, hunting_room:) = @calls << [:before_hunt, hunting_room]
        def hunt_tick(_buddy, counter:) = (@calls << [:hunt_tick, counter]) && :break
        def after_hunt(buddy, hunting_room:, counter:) = @calls << [:after_hunt, hunting_room, counter, buddy.hunt_stop_reason]
      end)
      buddy.next_hunt

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy).not_to have_received(:start_script)
      expect(calls).to eq([[:before_hunt, 100], [:after_hunt, 100, 0, :next_hunt]])
      expect(messages).to eq(['***STATUS*** Skipping hunt because next_hunt was called'])
      expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
      expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
    end

    it 'skips the hunt without starting combat-trainer when a before_hunt plugin calls next_hunt' do
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def before_hunt(buddy, hunting_room:) = (@calls << [:before_hunt, hunting_room]) && buddy.next_hunt
        def hunt_tick(_buddy, counter:) = (@calls << [:hunt_tick, counter]) && :break
        def after_hunt(_buddy, hunting_room:, counter:) = @calls << [:after_hunt, hunting_room, counter]
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:before_hunt, 100], [:after_hunt, 100, 0]])
      expect(buddy).not_to have_received(:start_script)
      expect(buddy.hunt_stop_reason).to eq(:next_hunt)
    end

    it 'gives a pending stop_hunting precedence over a pending next_hunt, keeping its cause' do
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      buddy.next_hunt
      buddy.stop_hunting
      buddy.instance_variable_set(:@stop_hunting_cause, :too_injured)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy).not_to have_received(:start_script)
      expect(buddy.hunt_stop_reason).to eq(:too_injured)
      expect(messages).to be_empty
      expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
    end

    # A relocating plugin's hunt_tick
    # reads @next_hunt on every tick, clears it and relocates
    # instead of ending the hunt. A next_hunt called during the hunt must
    # still reach it unchanged.
    it "hands a next_hunt called during the hunt to the plugins' hunt_tick, where a relocating plugin takes it and hunts on" do
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      # `;e $HUNTING_BUDDY.next_hunt` typed during the hunt, in the 1 s pause after tick 0.
      bound_hunt_loop(buddy, on_pause: ->(clock) { buddy.next_hunt if clock.ticks == 1 })
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(buddy, counter:)
          if buddy.instance_variable_get(:@next_hunt)
            buddy.instance_variable_set(:@next_hunt, false)
            @calls << [:relocate, counter]
          end
          :break if counter == 3
        end
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy).to have_received(:start_script).once
      expect(calls).to eq([[:relocate, 1]])
      expect(buddy.hunt_stop_reason).to be_nil
      expect(messages.grep(/manual intervention|Skipping hunt/)).to be_empty
    end

    it 'stops the hunt as :next_hunt, saying next_hunt was called, on a next_hunt called during it that no plugin takes' do
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(buddy, counter:)
          @calls << [:hunt_tick, counter]
          buddy.next_hunt if counter == 1
          nil
        end
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:hunt_tick, 0], [:hunt_tick, 1]])
      expect(buddy.hunt_stop_reason).to eq(:next_hunt)
      expect(messages).to include('***STATUS*** Stopping because next_hunt was called')
      expect(messages.grep(/manual intervention/)).to be_empty
      expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
    end

    # The moons check comes before the manual-stop check in the loop: a
    # next_hunt that lands on the tick it ends the hunt asked for exactly
    # that, so it is used up there, not left for the next hunt to report as
    # "called between hunts".
    it 'uses up a next_hunt that came in on the tick another check ended the hunt' do
      allow(DRCMM).to receive(:moons_visible?) { buddy.instance_variable_get(:@next_hunt) ? false : true }
      register(Class.new do
        def initialize(calls) = (@calls = calls)

        def hunt_tick(buddy, counter:)
          buddy.next_hunt if counter == 1
          nil
        end
      end)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_no_moons: true))

      expect(buddy.hunt_stop_reason).to eq(:no_moons)
      expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
    end

    it 'reports :manual_stop, not the previous hunt\'s reason, when the hunt is called off early' do
      buddy.hunt_stop_reason = :duration
      buddy.stop_hunting

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.hunt_stop_reason).to eq(:manual_stop)
    end

    it 'reports :too_injured when the room search found you too injured to search' do
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def after_hunt(buddy, counter:, **) = @calls << [:after_hunt, counter, buddy.hunt_stop_reason]
      end)
      buddy.instance_variable_set(:@settings, OpenStruct.new(custom_hunting_zones: {}, hunting_buddies: [], hunting_nemesis: [],
                                                             health_threshold: 0, stop_hunting_if_bleeding: false,
                                                             hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30))
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1] })
      buddy.instance_variable_set(:@escort_zones, {})
      buddy.instance_variable_set(:@hunting_buddies_max, 2)
      DRRoom.pcs = []
      DRRoom.group_members = []
      allow(buddy).to receive(:bleeding?).and_return(false)
      allow(DRC).to receive(:bput).with('search', any_args).and_return("You're not in any condition to be searching around")
      allow(DRCT).to receive(:find_empty_room) { |_rooms, _idle, predicate, *_rest| predicate.call(1) }

      buddy.find_hunting_room?(['rats'], 851)
      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(calls).to eq([[:after_hunt, 0, :too_injured]])
      expect(buddy.hunt_stop_reason).to eq(:too_injured)
    end

    it 'clears the previous hunt\'s reason when a plugin ends the hunt with :break' do
      register(Class.new do
        def initialize(calls) = (@calls = calls)
        def hunt_tick(*) = :break
      end)
      buddy.hunt_stop_reason = :duration

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy.hunt_stop_reason).to be_nil
    end

    context 'with a stop cause' do
      let(:messages) { [] }

      before { allow(DRC).to receive(:message) { |message| messages << message } }

      def stop_on_tick(counter_to_stop, &stop)
        HuntingBuddy.register_plugin(Class.new do
          define_method(:hunt_tick) { |buddy, counter:| stop.call(buddy) if counter == counter_to_stop }
        end.new)
      end

      it 'ends the hunt with the cause stop_hunting was called with, and says that cause' do
        stop_on_tick(1) { |b| b.stop_hunting(:too_injured) }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:too_injured)
        expect(messages).to include('***STATUS*** Stopping because you are too injured to hunt')
        expect(messages.grep(/manual intervention/)).to be_empty
      end

      it 'names a cause it has no text for in the status line rather than calling it manual intervention' do
        stop_on_tick(1) { |b| b.stop_hunting(:task_done) }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:task_done)
        expect(messages).to include('***STATUS*** Stopping because stop_hunting was called with :task_done')
      end

      # coordinator calls it with no argument (combat-trainer's SafetyProcess
      # now passes a cause).
      {
        'no argument'             => [[], :manual_stop],
        'nil'                     => [[nil], :manual_stop],
        'a String naming a cause' => [['too_injured'], :too_injured],
        'a padded String'         => [[' too_injured '], :too_injured],
        'a padded Symbol'         => [[:' too_injured '], :too_injured]
      }.each do |what, (args, reason)|
        it "reports #{reason.inspect} when stop_hunting is called with #{what}, saying nothing about the cause" do
          stop_on_tick(1) { |b| b.stop_hunting(*args) }

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy.hunt_stop_reason).to eq(reason)
          expect(messages.grep(/stop_hunting was called with/)).to be_empty
        end
      end

      # A cause it cannot use still stops (no raise on the caller's thread)
      # but is not lost silently.
      {
        'an empty String'  => [[''], 'String ""'],
        'a blank String'   => [['  '], 'String "  "'],
        'an empty Symbol'  => [[:''], 'Symbol :""'],
        'an Integer'       => [[42], 'Integer 42'],
        'a keyword cause:' => [[{ cause: :ct_vanish }], 'Hash {cause: :ct_vanish}']
      }.each do |what, (args, shown)|
        it "reports :manual_stop when stop_hunting is called with #{what}, saying what it was passed" do
          stop_on_tick(1) { |b| b.stop_hunting(*args) }

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy.hunt_stop_reason).to eq(:manual_stop)
          expect(messages).to include("***STATUS*** stop_hunting was called with #{shown}, " \
                                      'not a Symbol or a non-blank String; reporting it as manual intervention')
          expect(messages).to include('***STATUS*** Stopping because manual intervention')
        end
      end

      it 'takes stop_hunting(cause: ...) as a cause it cannot use: Ruby passes the keyword as a Hash' do
        stop_on_tick(1) { |b| b.stop_hunting(cause: :ct_vanish) }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:manual_stop)
        expect(messages.grep(/stop_hunting was called with Hash \{cause: :ct_vanish\}/).size).to eq(1)
      end

      # Safe from another script's thread means it never raises, whatever
      # the cause does: the flag is still set and the slip still reported.
      {
        'a BasicObject'                   => [-> { BasicObject.new }, /stop_hunting was called with BasicObject /],
        'an object whose #inspect raises' => [
          -> { Class.new { def inspect = raise('no inspect') }.new },
          /stop_hunting was called with #<Class:0x\h+> \(#inspect raised RuntimeError\)/
        ],
        'a String whose #to_s raises'     => [
          -> { Class.new(String) { def to_s = raise('no to_s') }.new('too_injured') },
          /stop_hunting was called with #<Class:0x\h+> "too_injured"/
        ]
      }.each do |what, (make, shown)|
        it "still stops, as :manual_stop, without raising, when stop_hunting is called with #{what}" do
          expect(buddy.stop_hunting(make.call)).to be(true)

          expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
          expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:manual_stop)
          expect(messages.grep(shown).size).to eq(1)
        end
      end

      it 'still stops, as :manual_stop, without raising, when saying what it was passed fails' do
        allow(DRC).to receive(:message).and_raise(IOError, 'closed stream')

        expect(buddy.stop_hunting(42)).to be(true)

        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
        expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:manual_stop)
      end

      it 'says what it was passed for a cause it cannot use even after a first stop_hunting set one' do
        stop_on_tick(1) do |b|
          b.stop_hunting(:too_injured)
          b.stop_hunting(42)
        end

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:too_injured)
        expect(messages.grep(/stop_hunting was called with Integer 42/).size).to eq(1)
      end

      # The hunt loop runs on hunting-buddy's thread and reads @stop_hunting;
      # a caller on another thread must never leave the flag set with no
      # cause yet. Every line and the return of stop_hunting are observed.
      it 'writes the cause before the flag, so the flag is never seen set without a cause' do
        seen = []
        trace = TracePoint.new(:line, :return) do
          seen << [buddy.instance_variable_get(:@stop_hunting), buddy.instance_variable_get(:@stop_hunting_cause)]
        end
        trace.enable(target: buddy.method(:stop_hunting)) { buddy.stop_hunting(:too_injured) }

        expect(seen).not_to be_empty
        expect(seen.last).to eq([true, :too_injured])
        expect(seen.select { |flag, cause| flag && cause.nil? }).to be_empty
      end

      it 'says manual intervention, as before, for a stop_hunting with no cause' do
        stop_on_tick(1, &:stop_hunting)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(messages).to include('***STATUS*** Stopping because manual intervention')
      end

      it 'keeps the first cause when stop_hunting is called again with another' do
        stop_on_tick(1) do |b|
          b.stop_hunting(:too_injured)
          b.stop_hunting # e.g. combat-trainer's safety stop right after
        end

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:too_injured)
        expect(messages).to include('***STATUS*** Stopping because you are too injured to hunt')
      end

      it 'keeps :manual_stop when a stop with no cause came first' do
        stop_on_tick(1) do |b|
          b.stop_hunting
          b.stop_hunting(:too_injured)
        end

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:manual_stop)
      end

      it 'returns true with or without a cause' do
        expect(buddy.stop_hunting(:too_injured)).to be(true)
        expect(buddy.stop_hunting).to be(true)
      end

      it "ends the hunt with the stop's cause when a next_hunt comes in on the same tick, and uses the next_hunt up" do
        stop_on_tick(1) do |b|
          b.next_hunt
          b.stop_hunting(:too_injured)
        end

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:too_injured)
        expect(messages).to include('***STATUS*** Stopping because you are too injured to hunt')
        expect(messages).not_to include('***STATUS*** Stopping because next_hunt was called')
        expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
      end

      it 'reports the cause to after_hunt when the stop called the hunt off before combat-trainer started' do
        after_hunt = []
        plugin = Object.new
        plugin.define_singleton_method(:after_hunt) { |b, counter:, **| after_hunt << [counter, b.hunt_stop_reason] }
        HuntingBuddy.register_plugin(plugin)
        buddy.stop_hunting(:ct_stunned)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy).not_to have_received(:start_script)
        expect(after_hunt).to eq([[0, :ct_stunned]])
      end
    end
  end

  # ===========================================================================
  # hunt: the burgle cooldown line is kept from one hunt to the next
  # ===========================================================================
  #
  # The game sends the heat-off line once, whenever the burgle cooldown runs
  # out: often between hunts, while hunting-buddy runs the after scripts,
  # walks or searches for the next room. Registering the flag again at each
  # hunt's start set it back to false (Flags.add does), so a line that came
  # in between hunts was lost and the character never stopped for burgle.

  describe '#hunt and the burgle cooldown line across hunts' do
    # deliver: a server line reaches the Flags matchers as lich-5's
    # DRParser hands it on.
    include GameLineFeed

    let(:buddy) { HuntingBuddy.allocate }
    let(:messages) { [] }
    let(:heat_off_line) do
      'A tingling on the back of your neck draws attention to itself by disappearing, ' \
        'making you believe the heat is off from your last break in.'
    end

    # Stand-in for combat-trainer's $COMBAT_TRAINER: running until stopped.
    let(:combat_trainer_class) do
      Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      buddy.instance_variable_set(:@stop_to_burgle, false)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRCT).to receive(:walk_to)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer_class.new }
      allow(buddy).to receive(:fput)
      allow(buddy).to receive(:encumbered?).and_return(false)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    context 'when the line arrives between two hunts' do
      it 'stops the next hunt for burgle on its first tick' do
        clock = bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))
        expect(buddy.hunt_stop_reason).to eq(:duration)

        deliver(heat_off_line) # on the walk to the next hunt's room
        ticks_before = clock.ticks
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
        expect(clock.ticks - ticks_before).to eq(1)
        expect(messages).to include("***STATUS*** Stopping because it's burgle time!")
      end

      it 'stops it too when stop_to_burgle is set in the settings rather than in the hunt' do
        buddy.instance_variable_set(:@stop_to_burgle, true)
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        deliver(heat_off_line)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5))

        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
      end

      it 'does not count a script echoing the line (DRC: > ...)' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver("DRC: > #{heat_off_line}")
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:duration)
      end
    end

    context 'when the line arrives after hunting-buddy started, before its first hunt' do
      # The real #initialize, as the script's entry runs it.
      let(:run) do
        $parse_args_model = true
        $script_vars = ['']
        $test_settings = OpenStruct.new(hometown: 'Crossing', health_threshold: 0, stop_hunting_if_bleeding: false,
                                        hunting_info: [{ :zone => 'rats', :duration => 30 }])
        $test_data = { town: { 'Crossing' => {} }, hunting: OpenStruct.new(escort_zones: {}, hunting_zones: {}) }
        HuntingBuddy.new
      end

      before { allow(HuntingBuddy).to receive(:load_plugins) }

      after { $HUNTING_BUDDY = nil }

      it 'stops that first hunt for burgle' do
        allow(run).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer_class.new }
        allow(run).to receive(:fput)
        allow(run).to receive(:encumbered?).and_return(false)
        bound_hunt_loop(run)

        deliver(heat_off_line) # during the before scripts, the walk or the room search
        run.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5, stop_on_burgle_cooldown: true))

        expect(run.hunt_stop_reason).to eq(:burgle_time)
      end
    end

    context 'with a heat-off line left from an earlier run' do
      # The real #initialize, as the script's entry runs it.
      let(:run) do
        $parse_args_model = true
        $script_vars = ['']
        $test_settings = OpenStruct.new(hometown: 'Crossing', health_threshold: 0, stop_hunting_if_bleeding: false,
                                        hunting_info: [{ :zone => 'rats', :duration => 30 }])
        $test_data = { town: { 'Crossing' => {} }, hunting: OpenStruct.new(escort_zones: {}, hunting_zones: {}) }
        HuntingBuddy.new
      end

      before { allow(HuntingBuddy).to receive(:load_plugins) }

      after { $HUNTING_BUDDY = nil }

      it 'does not stop the new run for it, as a burgle may have used it since' do
        # The earlier run's flag, still registered and set (its on_death did
        # not get as far as deleting it).
        Flags.add('hunting-buddy-stop-to-burgle', /^A tingling on the back of your neck/)
        deliver(heat_off_line)
        allow(run).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer_class.new }
        allow(run).to receive(:fput)
        allow(run).to receive(:encumbered?).and_return(false)
        bound_hunt_loop(run)

        run.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(run.hunt_stop_reason).to eq(:duration)
      end
    end

    context 'when the line arrives during a hunt' do
      it 'keeps it through a hunt that does not stop for burgle, and the next hunt that does stops on it' do
        bound_hunt_loop(buddy, on_pause: ->(clock) { deliver(heat_off_line) if clock.ticks == 3 })
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))
        expect(buddy.hunt_stop_reason).to eq(:duration)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
      end

      it 'uses the line up on the burgle stop, so the next hunt runs its time' do
        clock = bound_hunt_loop(buddy, on_pause: ->(c) { deliver(heat_off_line) if c.ticks == 3 })
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_burgle_cooldown: true))
        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
        ticks_before = clock.ticks

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:duration)
        expect(clock.ticks - ticks_before).to be > 50
      end
    end

    # burgle runs `burgle recall` right before it breaks in, and that is the
    # only trace of a burgle hunting-buddy can see: the wiki's setup runs
    # `burgle start` from a hunt's after scripts. Either reply means the
    # heat-off line that came before it is spent.
    context 'when a burgle runs between hunts' do
      let(:heat_gone_line) { 'The heat has died down from your last caper.' }
      let(:heat_on_line) { 'You should wait at least 32 roisaen for the heat to die down.' }

      it "forgets the heat-off line once burgle's recall finds the heat gone, so the next hunt runs its time" do
        clock = bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver(heat_off_line)  # while the first hunt winds down
        deliver(heat_gone_line) # `burgle start` in its after scripts, then the burgle
        ticks_before = clock.ticks
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:duration)
        expect(clock.ticks - ticks_before).to be > 50
        expect(messages).not_to include("***STATUS*** Stopping because it's burgle time!")
      end

      it 'forgets it too when the recall says the heat is back on' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver(heat_off_line)
        deliver(heat_on_line)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:duration)
      end

      it 'keeps a heat-off line that comes after the recall, and the next hunt stops for burgle on it' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver(heat_on_line)  # too early: burgle exits without breaking in
        deliver(heat_off_line) # the cooldown runs out on the walk
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
      end

      it 'forgets it when the burgle runs during a hunt that does not stop for burgle' do
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          deliver(heat_off_line) if clock.ticks == 3
          deliver(heat_gone_line) if clock.ticks == 5
        })
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:duration)
      end

      it 'does not count a script echoing the recall (DRC: > ...)' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver(heat_off_line)
        deliver("DRC: > #{heat_gone_line}")
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 5, stop_on_burgle_cooldown: true))

        expect(buddy.hunt_stop_reason).to eq(:burgle_time)
      end

      it 'resets the heat-off flag itself once a recall has spent it, for plugins that read it' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1, stop_on_burgle_cooldown: true))

        deliver(heat_off_line)
        deliver(heat_gone_line)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        expect(Flags['hunting-buddy-stop-to-burgle']).to be_falsey
      end
    end

    context 'with a familiar drag from an earlier hunt' do
      it 'still forgets the drag at the next hunt start, so that hunt does not walk back' do
        bound_hunt_loop(buddy)
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        deliver('Your spotted leopard grabs ahold of you and drags you down, out of combat.')
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        expect(messages).not_to include(a_string_starting_with('***STATUS*** Heading back to the hunting room'))
        expect(DRCT).not_to have_received(:walk_to)
      end
    end
  end

  # ===========================================================================
  # hunt: a room a plugin relocates you to is the hunt's room from then on
  # ===========================================================================
  #
  # A plugin's hunt_tick can walk you to another hunting room (a room-sharing
  # plugin does, and releases the room it left). The hunt used to keep the
  # room it began in, so a later familiar drag walked you back to the room
  # the plugin had given up, and after_hunt was told that room too.

  describe '#hunt after a plugin relocates mid-hunt' do
    # deliver: a server line reaches the Flags matchers as lich-5's
    # DRParser hands it on.
    include GameLineFeed

    let(:buddy) { HuntingBuddy.allocate }
    # The room you are in: a walk, a relocation or a familiar drag moves you.
    let(:room) { { id: 100 } }
    let(:walked_to) { [] }
    let(:after_hunt_rooms) { [] }
    # Verbatim from a log. The game sends it just before the room you were
    # dragged to, so the flag is set before the room changes.
    let(:drag_line) { 'Your sinewy leopard grabs ahold of you and drags you east, out of combat.' }

    # Stand-in for combat-trainer's $COMBAT_TRAINER: running until stopped.
    let(:combat_trainer_class) do
      Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      allow(Room).to receive(:current) { OpenStruct.new(id: room[:id]) }
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRCT).to receive(:walk_to) do |id|
        walked_to << id
        room[:id] = id
      end
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer_class.new }
      allow(buddy).to receive_messages(fput: nil, encumbered?: false, pause_script: nil, unpause_script: nil)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    # Registers a plugin whose hunt_tick runs steps[counter] (a lambda), if
    # any, and returns what it returns; its after_hunt records the
    # hunting_room it is given in after_hunt_rooms.
    def register_plugin(steps)
      rooms = after_hunt_rooms
      plugin = Object.new
      plugin.define_singleton_method(:hunt_tick) { |_buddy, counter:| steps[counter]&.call }
      plugin.define_singleton_method(:after_hunt) { |_buddy, hunting_room:, **| rooms << hunting_room }
      HuntingBuddy.register_plugin(plugin)
    end

    context 'when a familiar drags you a few ticks after a relocation' do
      it 'walks you back to the room the plugin relocated you to, and after_hunt gets that room' do
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          next unless clock.ticks == 3

          deliver(drag_line)
          room[:id] = 999
        })
        register_plugin(1 => -> { room[:id] = 200 }, 5 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([200])
        expect(after_hunt_rooms).to eq([200])
      end

      it 'walks you back to the room the plugin relocated you to when the drag lands during a later hunt_tick' do
        bound_hunt_loop(buddy)
        register_plugin(1 => -> { room[:id] = 200 }, 2 => lambda {
          deliver(drag_line)
          room[:id] = 999
          nil
        }, 4 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([200])
        expect(after_hunt_rooms).to eq([200])
      end
    end

    context 'with stop_on_familiar_drag, when a familiar drags you after a relocation' do
      it 'stops the hunt where you were dragged to, and after_hunt gets the room the plugin relocated you to' do
        buddy.instance_variable_set(:@stop_on_familiar_drag, true)
        bound_hunt_loop(buddy)
        register_plugin(1 => -> { room[:id] = 200 }, 2 => lambda {
          deliver(drag_line)
          room[:id] = 999
          nil
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:familiar_drag)
        expect(walked_to).to be_empty
        expect(after_hunt_rooms).to eq([200])
      end
    end

    context 'when the plugin relocates and ends the hunt on the same tick' do
      it 'gives after_hunt the room it relocated you to' do
        bound_hunt_loop(buddy)
        register_plugin(2 => lambda {
          room[:id] = 200
          :break
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(after_hunt_rooms).to eq([200])
      end
    end

    context 'when a familiar drag came in before the tick the plugin relocates on' do
      it 'keeps the relocation: you are not walked back to the room the plugin left' do
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          next unless clock.ticks == 2

          deliver(drag_line)
          room[:id] = 999
        })
        register_plugin(2 => -> { room[:id] = 200 }, 4 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).not_to include(100)
        expect(room[:id]).to eq(200)
        expect(after_hunt_rooms).to eq([200])
      end
    end

    context 'when a familiar drags you while a plugin runs its hunt_tick' do
      it 'does not take the room you were dragged to for the hunting room' do
        bound_hunt_loop(buddy)
        register_plugin(1 => lambda {
          deliver(drag_line)
          room[:id] = 999
          nil
        }, 3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    context 'when a familiar drag and a relocation land on the same tick, the drag after the relocation' do
      it 'does not take the room you were dragged to for the hunting room, and walks you back to the room you began in' do
        bound_hunt_loop(buddy)
        register_plugin(1 => lambda {
          room[:id] = 200
          deliver(drag_line)
          room[:id] = 999
          nil
        }, 3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    context 'when a second familiar drag comes in during the tick, with the first not yet walked back from' do
      it 'does not take the room the second drag left you in for the hunting room' do
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          next unless clock.ticks == 2

          deliver(drag_line)
          room[:id] = 998
        })
        register_plugin(2 => lambda {
          deliver(drag_line)
          room[:id] = 999
          nil
        }, 4 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    # The hunt reads the room, then the flag: a drag that lands between the
    # two reads is seen as a drag, never as a relocation. The drag lands on
    # the first room read after the plugin's tick, or in the tick's pause if
    # nothing reads the room before then.
    context 'when a familiar drag lands just as the tick ends, as the hunt reads the room' do
      it 'does not take the room you were dragged to for the hunting room' do
        drag_on_next_room_read = false
        drag = lambda do
          drag_on_next_room_read = false
          deliver(drag_line)
          room[:id] = 999
        end
        bound_hunt_loop(buddy, on_pause: ->(_clock) { drag.call if drag_on_next_room_read })
        allow(Room).to receive(:current) do
          drag.call if drag_on_next_room_read
          OpenStruct.new(id: room[:id])
        end
        register_plugin(1 => -> { drag_on_next_room_read = true }, 3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    # As the tick begins the hunt reads the flag, then the room. A drag that
    # lands after the room read (here: on the first room read after the
    # pause) is seen as a drag whichever of the two it follows.
    context 'when a familiar drag lands as the tick begins, just after the hunt reads the room' do
      it 'does not take the room you were dragged to for the hunting room' do
        drag_after_next_room_read = false
        bound_hunt_loop(buddy, on_pause: ->(clock) { drag_after_next_room_read = true if clock.ticks == 1 })
        allow(Room).to receive(:current) do
          current = OpenStruct.new(id: room[:id])
          if drag_after_next_room_read
            drag_after_next_room_read = false
            deliver(drag_line)
            room[:id] = 999
          end
          current
        end
        register_plugin(3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end

      # You are outside the hunting room as the tick begins (a walk back
      # after an earlier drag failed), so only the order of the reads tells
      # the drag from a relocation.
      it 'does not take the room you were dragged to for the hunting room when the tick began outside it' do
        drag_after_next_room_read = false
        walk_fails = true
        allow(DRCT).to receive(:walk_to) do |id|
          walked_to << id
          room[:id] = id unless walk_fails
          walk_fails = false
        end
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          case clock.ticks
          when 1
            deliver(drag_line)
            room[:id] = 998
          when 2 then drag_after_next_room_read = true
          end
        })
        allow(Room).to receive(:current) do
          current = OpenStruct.new(id: room[:id])
          if drag_after_next_room_read
            drag_after_next_room_read = false
            deliver(drag_line)
            room[:id] = 999
          end
          current
        end
        register_plugin(4 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100, 100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    # The game sends the drag line just before the room it dragged you to,
    # so the flag can be set before the tick while the room only changes
    # while the plugins run.
    context 'when a familiar drag came in before the tick and the room it dragged you to changes during the tick' do
      it 'does not take the room you were dragged to for the hunting room' do
        dragged_to = nil
        bound_hunt_loop(buddy, on_pause: lambda { |clock|
          next unless clock.ticks == 2

          deliver(drag_line)
          dragged_to = 999
        })
        register_plugin(2 => -> { room[:id] = dragged_to }, 4 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(walked_to).to eq([100])
        expect(after_hunt_rooms).to eq([100])
      end
    end

    context 'when the map does not know the room a plugin walked you to' do
      it 'keeps the room the hunt had, and does not raise' do
        bound_hunt_loop(buddy)
        allow(Room).to receive(:current) { room[:id] && OpenStruct.new(id: room[:id]) }
        register_plugin(1 => -> { room[:id] = nil }, 3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(after_hunt_rooms).to eq([100])
      end
    end

    context 'when the map knows the room but not its id' do
      it 'keeps the room the hunt had' do
        bound_hunt_loop(buddy)
        allow(Room).to receive(:current) { OpenStruct.new(id: room[:id]) }
        register_plugin(1 => -> { room[:id] = nil }, 3 => -> { :break })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(after_hunt_rooms).to eq([100])
      end
    end
  end

  # ===========================================================================
  # hunt: the plan's duration is minutes on the clock, not loop ticks
  # ===========================================================================

  describe '#hunt duration' do
    let(:buddy) { HuntingBuddy.allocate }

    # Stand-in for combat-trainer's $COMBAT_TRAINER: running until stopped.
    let(:combat_trainer) do
      Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end.new
    end

    # Every DRC.message, with the fake-clock second it was said at.
    let(:said) { [] }

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer }
      allow(buddy).to receive_messages(fput: nil, encumbered?: false)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    # Records every DRC.message with the fake-clock second it was said at.
    def record_messages(clock)
      allow(DRC).to receive(:message) { |message| said << [clock.elapsed, message] }
    end

    # A plugin whose hunt_tick takes `seconds` of the clock (as a real one
    # does when it walks, waits on a reply or checks the room) and records
    # the counter it is given; it returns :break on the tick given as
    # break_on_tick. Returns the counters seen.
    def slow_hunt_tick(clock, seconds:, break_on_tick: nil)
      seen = []
      plugin = Object.new
      plugin.define_singleton_method(:hunt_tick) do |_buddy, counter:|
        seen << counter
        clock.now += seconds
        :break if counter == break_on_tick
      end
      HuntingBuddy.register_plugin(plugin)
      seen
    end

    # Each tick pauses one second, but the work in a tick takes time too.
    # Counting ticks as seconds ran 60-minute hunts up to 73.5 minutes; with
    # 10-second ticks a 1-minute hunt ran 10 minutes.
    it 'stops a 1-minute hunt on the first tick a minute has gone by on the clock, when each tick takes 10 seconds' do
      clock = bound_hunt_loop(buddy)
      record_messages(clock)
      slow_hunt_tick(clock, seconds: 9)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(said).to include([69, '***STATUS*** Stopping because time']) # tick 6: 6 x 10 s + the plugin's 9 s
      expect(buddy.hunt_stop_reason).to eq(:duration)
    end

    it 'still gives hunt_tick and after_hunt the count of loop ticks, not seconds or minutes, when each tick takes 10 seconds' do
      clock = bound_hunt_loop(buddy)
      record_messages(clock)
      hunt_tick_counters = slow_hunt_tick(clock, seconds: 9)
      after_hunt_counters = []
      plugin = Object.new
      plugin.define_singleton_method(:after_hunt) { |_buddy, counter:, **| after_hunt_counters << counter }
      HuntingBuddy.register_plugin(plugin)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(hunt_tick_counters).to eq([0, 1, 2, 3, 4, 5, 6])
      expect(after_hunt_counters).to eq([6])
    end

    it 'counts the minutes left in the status line on the clock, every 60th tick, when each tick takes 10 seconds' do
      clock = bound_hunt_loop(buddy)
      record_messages(clock)
      slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      status_lines = said.map(&:last).grep(/minutes of hunting/)
      expect(status_lines).to eq(['***STATUS*** 30 minutes of hunting remaining',
                                  '***STATUS*** 20 minutes of hunting remaining']) # tick 60: 609 s in
    end

    it 'counts the minutes hunted in the status line on the clock for a hunt with no duration, when each tick takes 10 seconds' do
      clock = bound_hunt_loop(buddy)
      record_messages(clock)
      slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: nil))

      status_lines = said.map(&:last).grep(/minutes of hunting/)
      expect(status_lines).to eq(['***STATUS*** 0 minutes of hunting',
                                  '***STATUS*** 10 minutes of hunting']) # tick 60: 609 s in
    end

    context 'with a stop_on skill still short of the threshold' do
      before do
        buddy.instance_variable_set(:@stop_on_high_threshold, 32)
        allow(DRSkill).to receive(:getskillset).and_return('Weapon')
        allow(DRSkill).to receive(:getxp).with('Parry Ability').and_return(10)
      end

      it 'counts the minutes left in the "waiting on" status line on the clock, when each tick takes 10 seconds' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_high_skills: ['Parry Ability']))

        status_lines = said.map(&:last).grep(/minutes of hunting/)
        expect(status_lines).to eq(['***STATUS*** 30 minutes of hunting remaining or waiting on Parry Ability',
                                    '***STATUS*** 20 minutes of hunting remaining or waiting on Parry Ability']) # tick 60: 609 s in
      end

      it 'counts the minutes hunted in the "still waiting" status line on the clock for a hunt with no duration, when each tick takes 10 seconds' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: nil, stop_on_high_skills: ['Parry Ability']))

        status_lines = said.map(&:last).grep(/minutes of hunting/)
        expect(status_lines).to eq(['***STATUS*** 0 minutes of hunting, still waiting on Parry Ability',
                                    '***STATUS*** 10 minutes of hunting, still waiting on Parry Ability']) # tick 60: 609 s in
      end
    end

    it 'does not stop a 1-minute hunt at 59 seconds, and stops it at 60, with one-second ticks' do
      clock = bound_hunt_loop(buddy)
      record_messages(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      stops = said.select { |_at, message| message == '***STATUS*** Stopping because time' }
      expect(stops).to eq([[60, '***STATUS*** Stopping because time']])
    end

    it 'times the hunt from its first loop tick, not counting the wait for combat-trainer to get ready' do
      started = false
      allow(buddy).to receive(:start_script) { started = true }
      # The script is up at once; CombatTrainer is ready 20 s later.
      allow(Script).to receive(:running?).with('combat-trainer') { started && !combat_trainer.instance_variable_get(:@stopped) }
      clock = bound_hunt_loop(buddy, on_pause: ->(c) { $COMBAT_TRAINER = combat_trainer if c.elapsed >= 20 })
      record_messages(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(said).to include([80, '***STATUS*** Stopping because time'])
    end

    # The hunt's clock must not follow the computer's clock: setting it (by
    # hand or by a time sync) would end a hunt early or keep it going.
    it 'times the hunt on a clock that moves on while Time.now stands still' do
      allow(Time).to receive(:now).and_return(Time.at(1_765_000_000))

      before_wait = buddy.send(:monotonic_seconds)
      sleep 0.002
      after_wait = buddy.send(:monotonic_seconds)

      expect(after_wait).to be > before_wait
    end

    # CLOCK_REALTIME also moves while Time.now is stubbed, but it is the
    # computer's clock and jumps when that is set, so pin the clock id.
    it 'reads the hunt clock from CLOCK_MONOTONIC, not the settable CLOCK_REALTIME' do
      allow(Process).to receive(:clock_gettime).and_call_original
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_MONOTONIC).and_return(5.0)
      allow(Process).to receive(:clock_gettime).with(Process::CLOCK_REALTIME).and_return(99.0)

      expect(buddy.send(:monotonic_seconds)).to eq(5.0)
    end

    # The encumbrance check sat inside the every-60th-tick status block, so
    # with 10-second ticks a character who picked up too much kept hunting
    # for up to 10 minutes past the threshold. It now runs on the clock, once
    # a minute, while hunt_status and the status lines keep the 60th-tick
    # timing plugins and the wiki rely on.
    context 'with stop_on_encumbrance, checking encumbrance on the clock' do
      # Fake-clock seconds of every ENCUMBRANCE hunting-buddy sends.
      let(:encumbrance_checks) { [] }

      before do
        allow(buddy).to receive(:encumbered?).and_call_original
      end

      # Answers each ENCUMBRANCE with the next level given (the last one
      # repeats), as lich-5 DRC.check_encumbrance does: the level number of
      # the reply, e.g. 1 for "  Encumbrance : Light Burden" and 2 for
      # "  Encumbrance : Somewhat Burdened". Records when each was sent.
      def answer_encumbrance(clock, *levels)
        allow(DRC).to receive(:check_encumbrance) do
          encumbrance_checks << clock.elapsed
          levels.size > 1 ? levels.shift : levels.first
        end
      end

      # A plugin that records [fake-clock second, counter] for each
      # hunt_status it gets, and :hunt_status in the shared call log.
      def record_hunt_status(clock, calls = [])
        seen = []
        plugin = Object.new
        plugin.define_singleton_method(:hunt_status) do |_buddy, counter:, **|
          seen << [clock.elapsed, counter]
          calls << [:hunt_status, counter]
        end
        HuntingBuddy.register_plugin(plugin)
        seen
      end

      it 'checks encumbrance once a minute, while hunt_status still comes on ticks 0 and 60, when each tick takes 10 seconds' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)
        hunt_status_seen = record_hunt_status(clock)
        answer_encumbrance(clock, 1) # "  Encumbrance : Light Burden"

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: 2))

        # Tick n starts at 10n s and its plugin takes 9 s, so every 6th tick
        # is the first a minute after the last check.
        expect(encumbrance_checks).to eq([9, 69, 129, 189, 249, 309, 369, 429, 489, 549, 609])
        expect(hunt_status_seen).to eq([[9, 0], [609, 60]])
        expect(said.map(&:last).grep(/minutes of hunting/)).to eq(['***STATUS*** 30 minutes of hunting remaining',
                                                                   '***STATUS*** 20 minutes of hunting remaining'])
      end

      it 'stops for encumbrance a minute into the hunt, not on the 60th tick 10 minutes in, when each tick takes 10 seconds' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 9)
        allow(DRStats).to receive(:encumbrance).and_return('Somewhat Burdened')
        answer_encumbrance(clock, 1, 2) # Light Burden, then Somewhat Burdened

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: 2))

        expect(said).to include([69, '***STATUS*** Stopping because encumbrance: Somewhat Burdened, threshold: 2'])
        expect(buddy.hunt_stop_reason).to eq(:encumbrance)
        expect(encumbrance_checks).to eq([9, 69])
      end

      it 'checks encumbrance on ticks 0, 60 and 120 with one-second ticks, not on every tick' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 0, break_on_tick: 121)
        answer_encumbrance(clock, 1)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: 2))

        expect(encumbrance_checks).to eq([0, 60, 120])
      end

      # One tick that takes five minutes (a plugin walking, or a long pause)
      # gets its check at once; the next waits a full minute from that one.
      it 'checks on the tick after a five-minute gap, then a minute after that check' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        plugin = Object.new
        plugin.define_singleton_method(:hunt_tick) do |_buddy, counter:|
          clock.now += 300 if counter == 1
          :break if counter == 62
        end
        HuntingBuddy.register_plugin(plugin)
        answer_encumbrance(clock, 1)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: 2))

        expect(encumbrance_checks).to eq([0, 301, 361]) # tick 1 ends its plugin at 301 s; tick 61 starts at 361 s
      end

      it 'fires hunt_status before the encumbrance stop on a status tick, and says no minutes line' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        calls = []
        record_hunt_status(clock, calls)
        allow(DRStats).to receive(:encumbrance).and_return('Somewhat Burdened')
        allow(DRC).to receive(:check_encumbrance) do
          calls << :encumbrance_check
          2 # "  Encumbrance : Somewhat Burdened"
        end

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: 2))

        expect(calls).to eq([[:hunt_status, 0], :encumbrance_check])
        expect(buddy.hunt_stop_reason).to eq(:encumbrance)
        expect(said.map(&:last).grep(/minutes of hunting/)).to be_empty
      end

      it 'sends no ENCUMBRANCE at all during a hunt without stop_on_encumbrance' do
        clock = bound_hunt_loop(buddy)
        record_messages(clock)
        slow_hunt_tick(clock, seconds: 9, break_on_tick: 61)
        answer_encumbrance(clock, 11)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_encumbrance: nil))

        expect(encumbrance_checks).to be_empty
        expect(buddy.hunt_stop_reason).to be_nil
      end
    end
  end

  # ===========================================================================
  # hunt: the start and stop waits, timed on the fake clock
  # ===========================================================================

  describe '#hunt waits for combat-trainer' do
    let(:buddy) { HuntingBuddy.allocate }

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      # A live combat-trainer: its script runs exactly while the handle reports
      # running, as at the normal end of start_combat.
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive_messages(fput: nil, encumbered?: false)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    # Ends the hunt on its first tick and returns a hash that records the
    # fake-clock time of that tick under :first_tick_at.
    def break_on_first_tick(clock)
      seen = {}
      plugin = Object.new
      plugin.define_singleton_method(:hunt_tick) do |_buddy, counter:|
        seen[:first_tick_at] = clock.elapsed if counter.zero?
        :break
      end
      HuntingBuddy.register_plugin(plugin)
      seen
    end

    # the final wait used to have no bound, so a combat-trainer that
    # ignored stop held the hunt forever. It now tells combat-trainer to stop
    # once a second and, 180 s after the first stop (above combat-trainer's
    # own 120 s cap on its last kill, plus its cleanup), stops the script
    # itself and retreats.
    it 'tells a combat-trainer that ignores stop to stop once a second, then stops its script and retreats 180 s later' do
      deaf_combat_trainer = Class.new do
        attr_reader :stops

        def running = true
        def stop = (@stops = (@stops || 0) + 1)
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = deaf_combat_trainer }
      clock = bound_hunt_loop(buddy)
      script_alive = true
      allow(Script).to receive(:running?).with('combat-trainer') { started && script_alive }
      killed_at = nil
      allow(buddy).to receive(:stop_script).with('combat-trainer') do
        killed_at = clock.elapsed
        script_alive = false
      end
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(deaf_combat_trainer.stops).to eq(181) # at +0 and once a second up to +180
      expect(killed_at).to eq(180)
      expect(retreated_at).to eq(180)
      expect(messages).to include('***STATUS*** combat-trainer did not exit within 180 seconds of being told to stop; stopping it')
    end

    # Lich runs the stopped script's before_dying on another thread and lists
    # the script as running until it ends; the retreat waits for that, so
    # the two scripts do not send game commands at the same time.
    it 'retreats only once the stopped combat-trainer script has exited, 4 s into its before_dying' do
      deaf_combat_trainer = Class.new do
        def running = true
        def stop = nil
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = deaf_combat_trainer }
      clock = bound_hunt_loop(buddy)
      killed_at = nil
      allow(Script).to receive(:running?).with('combat-trainer') { started && (killed_at.nil? || clock.elapsed < killed_at + 4) }
      allow(buddy).to receive(:stop_script).with('combat-trainer') { killed_at = clock.elapsed }
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(killed_at).to eq(180)
      expect(retreated_at).to eq(184)
    end

    it 'retreats 10 s after stopping a combat-trainer script that still has not exited' do
      deaf_combat_trainer = Class.new do
        def running = true
        def stop = nil
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = deaf_combat_trainer }
      clock = bound_hunt_loop(buddy)
      allow(Script).to receive(:running?).with('combat-trainer') { started }
      allow(buddy).to receive(:stop_script).with('combat-trainer').once
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(retreated_at).to eq(190)
      expect(buddy).to have_received(:stop_script).once
      expect(messages.last).to eq('***STATUS*** combat-trainer still running 10 seconds after being stopped; retreating anyway')
    end

    # Script.running? blocks while hunting-buddy is paused (lich-5 v5.25.1
    # wait_while_paused!), so wall-clock time can jump inside one check. The
    # 180 s bound counts hunting-buddy's own pauses, so a long pause of every
    # script does not get a combat-trainer that is finishing its cleanup
    # stopped.
    it 'does not stop combat-trainer when hunting-buddy sat paused for 200 s inside the final wait' do
      deaf_combat_trainer = Class.new do
        def running = true
        def stop = nil
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = deaf_combat_trainer }
      clock = bound_hunt_loop(buddy)
      checks = 0
      allow(Script).to receive(:running?).with('combat-trainer') do
        next false unless started
        checks += 1
        clock.now += 200 if checks == 1 # paused (operator or another script) during the first final-wait check
        checks <= 10 # combat-trainer's cleanup ends 9 s of hunting-buddy pauses later
      end
      allow(buddy).to receive(:stop_script)
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(buddy).not_to have_received(:stop_script)
      expect(messages.grep(/did not exit|still running/)).to be_empty
      expect(clock.pauses).to eq(10)
    end

    it 'waits out a combat-trainer that exits 179 s after the stop, one second inside the bound, without stopping its script' do
      clock = bound_hunt_loop(buddy)
      slow_to_exit = Class.new do
        def initialize(clock) = (@clock = clock)
        def running = @stopped_at.nil? || @clock.elapsed < @stopped_at + 179
        def stop = (@stopped_at ||= @clock.elapsed)
      end.new(clock)
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = slow_to_exit }
      allow(buddy).to receive(:stop_script)
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(retreated_at).to eq(179)
      expect(buddy).not_to have_received(:stop_script)
    end

    # a stop sent while combat-trainer is still building (its handle
    # still nil) used to be lost, and the final wait never ended once the
    # late combat-trainer came up and hunted on. The stop sent each second of
    # the final wait reaches it.
    it 'stops a combat-trainer whose handle appears only after the hunt has ended, and retreats' do
      late_combat_trainer = Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
        def stopped? = @stopped || false
      end.new
      stub_lich_nil(:running, :stop) # Lich's nil answers for the handle while it is nil
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true } # the script runs; CombatTrainer.new has not returned yet
      allow(Script).to receive(:running?).with('combat-trainer') { started && !late_combat_trainer.stopped? }
      clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
        $COMBAT_TRAINER = late_combat_trainer if clock.elapsed == 35
      })
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      seen = break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(seen[:first_tick_at]).to eq(31) # the start wait gave up at 30 s
      expect(late_combat_trainer.stopped?).to be(true)
      expect(retreated_at).to eq(35)
    end

    it 'starts the hunt loop without pausing when combat-trainer is running as soon as start_script returns' do
      ready_combat_trainer = Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end.new
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = ready_combat_trainer }
      clock = bound_hunt_loop(buddy)
      seen = break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(seen[:first_tick_at]).to eq(0)
      expect(clock.pauses).to eq(0)
    end

    # combat-trainer takes 4-12 s to come up (median 5.3 s), so the start wait
    # usually ends partway through: it polls once a second and starts the
    # hunt loop on the first second the handle reports running.
    it 'starts the hunt loop on the second combat-trainer reports running, polling once a second' do
      clock = bound_hunt_loop(buddy)
      running_from_five_seconds = Class.new do
        def initialize(clock) = (@clock = clock)
        def running = !@stopped && @clock.elapsed >= 5
        def stop = (@stopped = true)
        def stopped? = @stopped || false
      end.new(clock)
      started = false
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = running_from_five_seconds }
      # The script runs from start_script on, while CombatTrainer is still building.
      allow(Script).to receive(:running?).with('combat-trainer') { started && !running_from_five_seconds.stopped? }
      seen = break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(seen[:first_tick_at]).to eq(5)
      expect(clock.pauses).to eq(5)
      expect(DRC).not_to have_received(:message).with(/not ready/)
    end

    # The real startup path: hunt sets $COMBAT_TRAINER to nil, and the handle
    # stays nil until the new combat-trainer publishes it. Until then the
    # start wait reads a nil handle's running as nil (with &.; Lich's NilClass
    # patch answers the same), so it keeps waiting while the script runs.
    it 'keeps waiting while the combat-trainer handle is still nil and starts once it appears' do
      ready_combat_trainer = Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
        def stopped? = @stopped || false
      end.new
      stub_lich_nil(:running)
      started = false
      allow(buddy).to receive(:start_script) { started = true }
      # The script runs from start_script on, while CombatTrainer is still building.
      allow(Script).to receive(:running?).with('combat-trainer') { started && !ready_combat_trainer.stopped? }
      publish_at_five = lambda do |clock|
        $COMBAT_TRAINER = ready_combat_trainer if clock.elapsed >= 5 && $COMBAT_TRAINER.nil?
      end
      clock = bound_hunt_loop(buddy, on_pause: publish_at_five)
      seen = break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(seen[:first_tick_at]).to eq(5)
      expect(clock.pauses).to eq(5)
      expect(DRC).to have_received(:retreat)
    end

    # One tick is one second of pause, which is what makes plan.duration
    # minutes (counter / 60): ticks 0..59 each pause 1 s, tick 60 stops.
    it 'ends a 1-minute hunt for :duration after 60 one-second ticks on the fake clock' do
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      clock = bound_hunt_loop(buddy)
      stopped_at = nil
      combat_trainer = Class.new do
        def initialize(on_stop) = (@on_stop = on_stop)
        def running = !@stopped
        def stop = (@stopped = true) && @on_stop.call
      end.new(-> { stopped_at = clock.elapsed })
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = combat_trainer }
      allow(buddy).to receive(:yiamura_all_done?).and_return(true)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

      expect(buddy.hunt_stop_reason).to eq(:duration)
      expect(messages).to include('***STATUS*** Stopping because time')
      expect(stopped_at).to eq(60)
      expect(clock.ticks).to eq(61)
      expect(clock.pauses).to eq(60)
    end

    # The script is alive but CombatTrainer never reports running (still
    # building after 30 s): the wait gives up at 30 seconds,
    # says so, and the hunt goes on, since the combat-trainer script is still
    # running.
    it 'gives up waiting for combat-trainer to report running after 30 seconds while its script is alive, and says so' do
      never_ready_combat_trainer = Class.new do
        def running = false
        def stop = (@stopped = true)
        def stopped? = @stopped || false
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = never_ready_combat_trainer }
      allow(Script).to receive(:running?).with('combat-trainer') { started && !never_ready_combat_trainer.stopped? }
      messages = []
      allow(DRC).to receive(:message) { |message| messages << message }
      clock = bound_hunt_loop(buddy)
      seen = break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(seen[:first_tick_at]).to eq(31)
      expect(messages).to include('***STATUS*** combat-trainer not ready after 30 seconds; hunting on')
    end

    it 'stops combat-trainer and retreats only once it reports it is no longer running' do
      clock = bound_hunt_loop(buddy)
      three_seconds_to_exit = Class.new do
        def initialize(clock) = (@clock = clock)
        def running = @stopped_at.nil? || @clock.elapsed < @stopped_at + 3
        def stop = (@stopped_at ||= @clock.elapsed) # a repeated stop changes nothing, as CombatTrainer#stop
      end.new(clock)
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = three_seconds_to_exit }
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(retreated_at).to eq(3)
    end

    it 'keeps waiting to retreat while the combat-trainer script is still alive after running goes false' do
      clock = bound_hunt_loop(buddy)
      stops_at_once = Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end.new
      started = false # Lich lists the script as running from start_script on
      allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = stops_at_once }
      allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 2 }
      retreated_at = nil
      allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
      break_on_first_tick(clock)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

      expect(retreated_at).to eq(2)
    end

    # CombatTrainer#hidden_after_vanish? says a safety Vanish left the
    # character unseen; the hunt then ends without hunting-buddy's retreat.
    describe 'the after-hunt retreat after a safety Vanish' do
      # A combat-trainer that stops at once and answers hidden_after_vanish?
      # with `unseen`.
      def combat_trainer_answering_hidden_after_vanish(unseen)
        Class.new do
          define_method(:hidden_after_vanish?) { unseen }
          def running = !@stopped
          def stop = (@stopped = true)
        end.new
      end

      before do
        allow(DRC).to receive(:retreat)
        allow(DRC).to receive(:message)
        break_on_first_tick(bound_hunt_loop(buddy))
      end

      it 'does not retreat, and says why, while combat-trainer reports the character unseen after a Vanish' do
        trainer = combat_trainer_answering_hidden_after_vanish(true)
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = trainer }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(DRC).not_to have_received(:retreat)
        expect(DRC).to have_received(:message).with('Not retreating: still unseen after a Vanish.')
      end

      [false, nil].each do |answer|
        it "retreats once when combat-trainer answers hidden_after_vanish? with #{answer.inspect}" do
          trainer = combat_trainer_answering_hidden_after_vanish(answer)
          allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = trainer }

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(DRC).to have_received(:retreat).once
          expect(DRC).not_to have_received(:message).with('Not retreating: still unseen after a Vanish.')
        end
      end

      it 'retreats once when an older combat-trainer has no hidden_after_vanish? (a partial update or a custom/ copy)' do
        older_trainer = Class.new do
          def running = !@stopped
          def stop = (@stopped = true)
        end.new
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = older_trainer }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(DRC).to have_received(:retreat).once
      end

      it 'does not expose the check on $HUNTING_BUDDY: it is private' do
        expect(buddy.respond_to?(:hidden_after_vanish?)).to be(false)
      end
    end

    # hunting-buddy checks every tick that the
    # combat-trainer script is still running. When it is not, the hunt ends
    # with :combat_trainer_stopped, saying whether combat-trainer died
    # mid-hunt or never started, and every remaining hunt ends too
    # (stop_hunting with that cause). Before, the hunt ran out its whole
    # duration with nothing fighting and was reported as :duration.
    context 'when the combat-trainer script is not running' do
      let(:messages) { [] }

      before do
        allow(DRC).to receive(:message) { |message| messages << message }
      end

      it 'ends the hunt with :combat_trainer_stopped on the second tick after the script dies mid-hunt, though its handle still says running' do
        # A ;kill or crash before running was cleared on every exit left #running true on a dead script.
        stale_handle = Class.new do
          def running = true
          def stop = nil
        end.new
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = stale_handle }
        allow(buddy).to receive(:stop_script)
        clock = bound_hunt_loop(buddy)
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 10 }
        retreated_at = nil
        allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer is no longer running')
        expect(clock.ticks).to eq(12) # ticks at +0..+11: the script died before the +10 tick, gone at +10 and +11
        # The final wait goes by the script alone: the stale running=true handle
        # neither holds the retreat nor gets a dead script stopped.
        expect(retreated_at).to eq(11)
        expect(DRC).to have_received(:retreat).once
        expect(buddy).not_to have_received(:stop_script)
      end

      it 'ends the hunt on the second tick with :combat_trainer_stopped when the script exits before CombatTrainer is built, without the 30 s wait' do
        stub_lich_nil(:running, :stop) # Lich's nil answers for the handle, never set
        allow(buddy).to receive(:start_script).and_return(true) # Lich starts the script (a Script), which then exits inside CombatTrainer.new
        allow(Script).to receive(:running?).with('combat-trainer').and_return(false)
        clock = bound_hunt_loop(buddy)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer never started')
        expect(messages.grep(/Stopping because time/)).to be_empty
        expect(clock.ticks).to eq(2) # gone on two ticks in a row (COMBAT_TRAINER_MISSING_TICKS)
        expect(clock.pauses).to eq(1)
        expect(DRC).to have_received(:retreat).once
      end

      it 'leaves the start wait the second the script exits, 5 s into building CombatTrainer, and says it never started' do
        stub_lich_nil(:running, :stop)
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true }
        clock = bound_hunt_loop(buddy)
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 5 } # e.g. the invalid-stance exit

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer never started')
        expect(messages.grep(/not ready/)).to be_empty
        expect(clock.pauses).to eq(6) # 5 in the start wait, then one between the two ticks the script is gone
        expect(clock.ticks).to eq(2)
      end

      it 'says died, not never started, when combat-trainer reported running and its script ended later with running false' do
        finished = Class.new do
          def initialize(clock) = (@clock = clock)
          def running = @clock.elapsed < 7 # #running false once start_combat returned
          def stop = nil
        end
        clock = bound_hunt_loop(buddy)
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = finished.new(clock) }
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 8 }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer is no longer running')
        expect(messages.grep(/never started/)).to be_empty
      end

      # combat-trainer reported running in the start wait, then its script
      # ended before the first liveness check, here while a tick-0 hunt_tick
      # plugin was busy (as a plugin's relocation can be).
      it 'says died, not never started, when the script ends during the first tick after combat-trainer reported running' do
        handle = Class.new do
          attr_writer :alive

          def running = @alive
          def stop = nil
        end.new
        handle.alive = true
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = handle }
        allow(Script).to receive(:running?).with('combat-trainer') { started && handle.running }
        plugin = Object.new
        plugin.define_singleton_method(:hunt_tick) { |_buddy, counter:| handle.alive = false if counter.zero? }
        HuntingBuddy.register_plugin(plugin)
        clock = bound_hunt_loop(buddy)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer is no longer running')
        expect(messages.grep(/never started|not ready/)).to be_empty
        expect(clock.ticks).to eq(2)
        expect(clock.pauses).to eq(1)
      end

      # a fleet manager's restart kills combat-trainer, waits for it to leave
      # Lich's list, then starts it again at once with the old copy's args
      # (a fleet manager's restart). A tick that
      # lands in that gap sees the script gone; the next sees the new copy.
      it 'hunts on with the new copy when a restart leaves the script missing on one tick only' do
        handle_class = Class.new do
          def running = true
          def stop = nil
        end
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          $COMBAT_TRAINER = handle_class.new if clock.elapsed == 11 # the restarted copy publishes its handle
        })
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = handle_class.new }
        allow(buddy).to receive(:yiamura_all_done?).and_return(true)
        script_running = ->(elapsed) { elapsed < 10 || elapsed >= 11 } # gone on the +10 tick only
        stop_after = 15 # end the hunt, then let the final wait see the script exit
        allow(Script).to receive(:running?).with('combat-trainer') do
          next false unless started
          clock.elapsed < stop_after && script_running.call(clock.elapsed)
        end
        plugin = Object.new
        plugin.define_singleton_method(:hunt_tick) { |_buddy, counter:| :break if counter == stop_after }
        HuntingBuddy.register_plugin(plugin)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to be_nil # the plugin's :break, not :combat_trainer_stopped
        expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
        expect(messages.grep(/combat-trainer/)).to be_empty
        expect(clock.ticks).to eq(16)
      end

      it 'says died when combat-trainer came up only after the 30 s start wait gave up, then its script ended' do
        late = Class.new do
          def running = true
          def stop = nil
        end.new
        stub_lich_nil(:running)
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true } # CombatTrainer.new still running when the start wait gives up
        clock = bound_hunt_loop(buddy, on_pause: ->(clock) { $COMBAT_TRAINER = late if clock.elapsed == 35 })
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 40 }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(messages).to include('***STATUS*** Stopping because combat-trainer is no longer running')
        expect(messages.grep(/never started/)).to be_empty
      end

      it 'ends every hunt after it: the next hunt reports :combat_trainer_stopped and starts no combat-trainer' do
        clock = bound_hunt_loop(buddy)
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = Class.new { def running = true; def stop = nil }.new }
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 3 }
        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
        expect(buddy).to have_received(:start_script).once
      end

      it 'reports :manual_stop when stop_hunting came in before the script ended (as SafetyProcess does), not :combat_trainer_stopped' do
        stops_at_once = Class.new do
          def running = !@stopped
          def stop = (@stopped = true)
        end.new
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = stops_at_once }
        clock = bound_hunt_loop(buddy, on_pause: lambda { |clock|
          if clock.elapsed == 5
            buddy.stop_hunting
            stops_at_once.stop # its cleanup was done before hunting-buddy's next tick
          end
        })

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:manual_stop)
        expect(messages).to include('***STATUS*** Stopping because manual intervention')
        expect(messages.grep(/combat-trainer/)).to be_empty
        expect(clock.ticks).to eq(6)
      end

      it 'reports :bleeding when you are bleeding on the tick the script is found gone' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: true))
        clock = bound_hunt_loop(buddy)
        started = false # Lich lists the script as running from start_script on
        allow(buddy).to receive(:start_script) { started = true; $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
        allow(buddy).to receive(:bleeding?) { clock.elapsed >= 4 }
        allow(Script).to receive(:running?).with('combat-trainer') { started && clock.elapsed < 4 }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.hunt_stop_reason).to eq(:bleeding)
        expect(buddy.stopped_for_bleeding).to be(true)
      end

      # Control. Script.running? is also true for a paused script (lich-5
      # v5.25.1 Script.running? looks only at the running list), so a pause by
      # empathylink or the familiar-drag walk does not end the hunt.
      it 'hunts the whole duration while the combat-trainer script keeps running' do
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
        allow(buddy).to receive(:yiamura_all_done?).and_return(true)
        clock = bound_hunt_loop(buddy)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 1))

        expect(buddy.hunt_stop_reason).to eq(:duration)
        expect(clock.ticks).to eq(61)
      end
    end

    # when combat-trainer was already running as
    # a hunt started (started by hand or by another script, or the previous
    # hunt's copy that outlived its kill), Lich refused hunting-buddy's start
    # ("combat-trainer is already running"), hunt cleared the handle, hunted
    # on with the old copy's args and never reached it with a stop, and the
    # final wait lasted until something else ended it. hunt now stops it
    # through the bounded final-wait helper and starts a fresh one.
    context 'when combat-trainer is already running at hunt start' do
      let(:messages) { [] }
      # A combat-trainer that exits 3 s after its first stop, as
      # CombatTrainer finishes its cleanup steps.
      let(:three_seconds_to_exit) do
        Class.new do
          attr_reader :stopped_at

          def initialize(clock) = (@clock = clock)
          def running = @stopped_at.nil? || @clock.elapsed < @stopped_at + 3
          def stop = (@stopped_at ||= @clock.elapsed)
        end
      end
      let(:fresh_combat_trainer) do
        Class.new do
          def running = !@stopped
          def stop = (@stopped = true)
        end.new
      end

      before do
        allow(DRC).to receive(:message) { |message| messages << message }
      end

      it "stops it, waits for it to exit, then starts a fresh one with this hunt's args" do
        clock = bound_hunt_loop(buddy)
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy # `;combat-trainer d0` typed before hunting-buddy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        starts = []
        allow(buddy).to receive(:start_script) do |name, args|
          next nil if running_copy&.running # Lich: "combat-trainer is already running"

          starts << [name, args, clock.elapsed]
          running_copy = $COMBAT_TRAINER = fresh_combat_trainer
        end
        allow(buddy).to receive(:stop_script) { running_copy = nil }
        seen = break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: %w[d2 construct], duration: 30))

        expect(messages.first(2)).to eq(["***STATUS*** Beginning hunt '[\"d2\", \"construct\"]' for '30' minutes",
                                         "***STATUS*** combat-trainer is already running; stopping it to start this hunt's own"])
        expect(old_copy.stopped_at).to eq(0)
        expect(starts).to eq([['combat-trainer', %w[d2 construct], 3]])
        expect(seen[:first_tick_at]).to eq(3)
        expect(buddy).not_to have_received(:stop_script)
        expect(DRC).to have_received(:retreat).once
      end

      it 'stops its script 180 s on when it ignores stop, then starts a fresh one' do
        clock = bound_hunt_loop(buddy)
        ignores_stop = Class.new do
          attr_reader :stops

          def running = true
          def stop = (@stops = (@stops || 0) + 1)
        end.new
        running_copy = ignores_stop
        $COMBAT_TRAINER = ignores_stop
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        started_at = nil
        allow(buddy).to receive(:start_script) do
          next nil if running_copy&.running # Lich: "combat-trainer is already running"

          started_at = clock.elapsed
          running_copy = $COMBAT_TRAINER = fresh_combat_trainer
        end
        killed_at = nil
        allow(buddy).to receive(:stop_script).with('combat-trainer') do
          killed_at = clock.elapsed
          running_copy = nil
        end
        seen = break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(ignores_stop.stops).to eq(181) # at +0 and once a second up to +180
        expect(killed_at).to eq(180)
        expect(started_at).to eq(180)
        expect(seen[:first_tick_at]).to eq(180)
        expect(messages).to include('***STATUS*** combat-trainer did not exit within 180 seconds of being told to stop; stopping it')
      end

      # Lich's kill normally ends a script at once; this one is still listed
      # 10 s after it (its before_dying stuck). Lich would refuse the new
      # start, and the hunt used to go on anyway with no combat-trainer of
      # its own, for the whole plan, repeating the 190 s stop at every hunt.
      # It now starts nothing and ends every hunt, as for a combat-trainer
      # that never starts.
      it 'starts nothing and ends every hunt when the old copy outlives its kill' do
        clock = bound_hunt_loop(buddy)
        stuck = Class.new do
          def running = true
          def stop = nil
        end.new
        $COMBAT_TRAINER = stuck
        allow(Script).to receive(:running?).with('combat-trainer').and_return(true)
        allow(buddy).to receive(:start_script).and_return(nil) # Lich: "combat-trainer is already running"
        allow(buddy).to receive(:stop_script)
        retreated_at = nil
        allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
        hooks = []
        plugin = Object.new
        plugin.define_singleton_method(:before_hunt) { |_buddy, hunting_room:| hooks << [:before_hunt, hunting_room] }
        plugin.define_singleton_method(:hunt_tick) { |_buddy, counter:| hooks << [:hunt_tick, counter] }
        plugin.define_singleton_method(:after_hunt) { |_buddy, hunting_room:, counter:| hooks << [:after_hunt, hunting_room, counter] }
        HuntingBuddy.register_plugin(plugin)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(messages.last(2)).to eq(
          ['***STATUS*** combat-trainer still running 10 seconds after being stopped; not starting this hunt',
           '***STATUS*** Stopping because combat-trainer could not be stopped']
        )
        expect(buddy).not_to have_received(:start_script)
        expect(hooks).to eq([[:before_hunt, 100], [:after_hunt, 100, 0]])
        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
        expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:combat_trainer_stuck)
        expect(retreated_at).to eq(190)
      end

      # A stop_hunting that arrives while hunt waits for the old copy to exit
      # used to be seen only on the first tick, after a fresh combat-trainer
      # had been started (and was then stopped again at once).
      it 'starts nothing when stop_hunting comes in while it waits for the old copy to exit' do
        clock = bound_hunt_loop(buddy, on_pause: ->(c) { buddy.stop_hunting if c.elapsed == 1 })
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        allow(buddy).to receive(:start_script) { running_copy = $COMBAT_TRAINER = fresh_combat_trainer }
        after_hunt = []
        plugin = Object.new
        plugin.define_singleton_method(:after_hunt) { |b, counter:, **| after_hunt << [counter, b.hunt_stop_reason] }
        HuntingBuddy.register_plugin(plugin)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy).not_to have_received(:start_script)
        expect(after_hunt).to eq([[0, :manual_stop]])
        expect(messages.last).to eq('***STATUS*** Stopping because manual intervention')
      end

      it "names stop_hunting's cause when one comes in while it waits for the old copy to exit" do
        clock = bound_hunt_loop(buddy, on_pause: ->(c) { buddy.stop_hunting(:too_injured) if c.elapsed == 1 })
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        allow(buddy).to receive(:start_script) { running_copy = $COMBAT_TRAINER = fresh_combat_trainer }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy).not_to have_received(:start_script)
        expect(buddy.hunt_stop_reason).to eq(:too_injured)
        expect(messages.last).to eq('***STATUS*** Stopping because you are too injured to hunt')
      end

      it 'starts nothing and moves on when next_hunt comes in while it waits for the old copy to exit' do
        clock = bound_hunt_loop(buddy, on_pause: ->(c) { buddy.next_hunt if c.elapsed == 1 })
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        allow(buddy).to receive(:start_script) { running_copy = $COMBAT_TRAINER = fresh_combat_trainer }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy).not_to have_received(:start_script)
        expect(buddy.hunt_stop_reason).to eq(:next_hunt)
        expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
        expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
        # Skipped, not stopped: main goes on to the next hunt.
        expect(messages.last).to eq('***STATUS*** Skipping hunt because next_hunt was called')
        expect(messages).not_to include('***STATUS*** Stopping because manual intervention')
      end

      it 'says nothing about it and starts at once when combat-trainer is not running at hunt start' do
        clock = bound_hunt_loop(buddy)
        previous = three_seconds_to_exit.new(clock) # the previous run's handle, still saying running; its script long gone
        $COMBAT_TRAINER = previous
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = fresh_combat_trainer }
        allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER.equal?(fresh_combat_trainer) && fresh_combat_trainer.running }
        seen = break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(messages.grep(/already running/)).to be_empty
        expect(previous.stopped_at).to be_nil
        expect(seen[:first_tick_at]).to eq(0)
        expect(buddy).to have_received(:start_script).once
      end

      # a next_hunt already set as the hunt starts can only have come
      # in while the hunt was being set up (main clears one left over from
      # between hunts at the top of each hunt; see '#main with next_hunt
      # outside the hunt loop'). It used to be left for the first
      # hunt_tick, so combat-trainer was started (and a running copy
      # stopped) only to be stopped on tick 0. It now calls the hunt off
      # right after before_hunt, as a stop_hunting does: nothing is started
      # and no hunt_tick sees it. A combat-trainer already running is still
      # stopped, as the start used to stop it: no hunt of this run would stop
      # it otherwise. A next_hunt that comes in during the hunt still reaches
      # the plugins' hunt_tick (see '#hunt lifecycle').
      context 'with a next_hunt called while the hunt was being set up' do
        let(:consumed) { [] }

        before do
          moradu_like = Object.new
          seen = consumed
          moradu_like.define_singleton_method(:hunt_tick) do |b, counter:|
            if b.instance_variable_get(:@next_hunt)
              b.instance_variable_set(:@next_hunt, false)
              seen << counter
            end
            :break if counter == 2
          end
          HuntingBuddy.register_plugin(moradu_like)
          buddy.next_hunt
        end

        it 'starts no combat-trainer and skips the hunt when none was running' do
          bound_hunt_loop(buddy)
          allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = fresh_combat_trainer }

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy).not_to have_received(:start_script)
          expect(consumed).to be_empty
          expect(buddy.hunt_stop_reason).to eq(:next_hunt)
          expect(messages).to eq(['***STATUS*** Skipping hunt because next_hunt was called'])
        end

        it 'stops a combat-trainer that was running, waits for it to exit and starts none' do
          clock = bound_hunt_loop(buddy)
          old_copy = three_seconds_to_exit.new(clock)
          running_copy = old_copy
          $COMBAT_TRAINER = old_copy
          allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
          allow(buddy).to receive(:start_script) { running_copy = $COMBAT_TRAINER = fresh_combat_trainer }
          hooks = []
          plugin = Object.new
          plugin.define_singleton_method(:after_hunt) { |_buddy, counter:, **| hooks << [:after_hunt, clock.elapsed, counter] }
          HuntingBuddy.register_plugin(plugin)

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(old_copy.stopped_at).to eq(0)
          expect(old_copy.running).to be(false)
          # after_hunt fires once the old copy is gone.
          expect(hooks).to eq([[:after_hunt, 3, 0]])
          expect(buddy).not_to have_received(:start_script)
          expect(consumed).to be_empty
          expect(buddy.hunt_stop_reason).to eq(:next_hunt)
          expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
          expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
          expect(messages).to eq(['***STATUS*** Skipping hunt because next_hunt was called',
                                  '***STATUS*** combat-trainer is already running; stopping it as this hunt is skipped'])
        end

        it 'ends every hunt when the running combat-trainer outlives its kill' do
          bound_hunt_loop(buddy)
          stuck = Class.new do
            def running = true
            def stop = nil
          end.new
          $COMBAT_TRAINER = stuck
          allow(Script).to receive(:running?).with('combat-trainer').and_return(true)
          allow(buddy).to receive(:start_script)
          allow(buddy).to receive(:stop_script)

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(buddy).not_to have_received(:start_script)
          expect(buddy).to have_received(:stop_script).with('combat-trainer')
          expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
          expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
          expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:combat_trainer_stuck)
          expect(messages.last).to eq('***STATUS*** combat-trainer still running 10 seconds after being stopped; ending all hunting')
        end

        # A stop leaves a running combat-trainer alone here, as before
        # (it never reached the start).
        it 'leaves a combat-trainer that was running alone when a stop came in with the next_hunt' do
          buddy.stop_hunting
          clock = bound_hunt_loop(buddy)
          old_copy = three_seconds_to_exit.new(clock)
          $COMBAT_TRAINER = old_copy
          allow(Script).to receive(:running?).with('combat-trainer') { old_copy.running }
          allow(buddy).to receive(:start_script)

          buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

          expect(old_copy.stopped_at).to be_nil
          expect(buddy).not_to have_received(:start_script)
          expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
          expect(messages).to be_empty
        end
      end

      it "reports the cause of a stop_hunting that came in during the wait as the hunt's stop reason" do
        clock = bound_hunt_loop(buddy, on_pause: lambda { |c|
          next unless c.elapsed == 1

          buddy.instance_variable_set(:@stop_hunting_cause, :combat_trainer_stopped) # as #hunt's missing-script check leaves it
          buddy.stop_hunting
        })
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        allow(buddy).to receive(:start_script)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy).not_to have_received(:start_script)
        expect(buddy.hunt_stop_reason).to eq(:combat_trainer_stopped)
      end

      it 'turns room descriptions back on before the retreat when it calls the hunt off' do
        clock = bound_hunt_loop(buddy, on_pause: ->(c) { buddy.stop_hunting if c.elapsed == 1 })
        old_copy = three_seconds_to_exit.new(clock)
        running_copy = old_copy
        $COMBAT_TRAINER = old_copy
        allow(Script).to receive(:running?).with('combat-trainer') { running_copy&.running || false }
        allow(buddy).to receive(:start_script)
        events = []
        allow(buddy).to receive(:fput) { |command| events << [:fput, command] }
        allow(DRC).to receive(:retreat) { events << [:retreat] }

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, disable_room_descriptions: true))

        expect(buddy).not_to have_received(:start_script)
        expect(events).to eq([[:fput, 'flag description off'], [:fput, 'flag description on'], [:retreat]])
      end
    end

    # Lich's Script.running? reads only the running list, but Script.start
    # also refuses ("is already running") while a stopped copy is still on
    # the stopping list with its cleanup unfinished (lich-5 lib/common/
    # script.rb Script.__active_named_script). A start in that window used
    # to be lost silently: no combat-trainer, and the hunt ended as "never
    # started".
    context "when Lich refuses this hunt's start (a stopped copy's cleanup still finishing)" do
      let(:messages) { [] }
      let(:fresh_combat_trainer) do
        Class.new do
          def running = !@stopped
          def stop = (@stopped = true)
        end.new
      end

      before do
        allow(DRC).to receive(:message) { |message| messages << message }
      end

      it 'tries again a second later and hunts with the copy it starts' do
        clock = bound_hunt_loop(buddy)
        attempts = []
        allow(buddy).to receive(:start_script) do |name, args|
          attempts << [name, args, clock.elapsed]
          next nil if attempts.size == 1 # Lich: "combat-trainer is already running"

          $COMBAT_TRAINER = fresh_combat_trainer
        end
        seen = break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: %w[d2], duration: 30))

        expect(attempts).to eq([['combat-trainer', %w[d2], 0], ['combat-trainer', %w[d2], 1]])
        expect(seen[:first_tick_at]).to eq(1)
        expect(buddy.hunt_stop_reason).to be_nil
        expect(fresh_combat_trainer.running).to be(false) # stopped at the end of the hunt
      end

      it 'gives up after five refusals, says so and ends every hunt' do
        clock = bound_hunt_loop(buddy)
        attempts = []
        allow(buddy).to receive(:start_script) { attempts << clock.elapsed and nil }
        after_hunt = []
        plugin = Object.new
        plugin.define_singleton_method(:hunt_tick) { |*, **| raise 'the hunt loop must not run' }
        plugin.define_singleton_method(:after_hunt) { |b, counter:, **| after_hunt << [counter, b.hunt_stop_reason] }
        HuntingBuddy.register_plugin(plugin)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(attempts).to eq([0, 1, 2, 3, 4])
        expect(messages.last).to eq('***STATUS*** Stopping because Lich refused to start combat-trainer 5 times')
        expect(messages.grep(/never started/)).to be_empty
        expect(after_hunt).to eq([[0, :combat_trainer_stopped]])
        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
        expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:combat_trainer_refused)
        expect(buddy.instance_variable_get(:@combat_trainer_started)).to be(false)
        expect(DRC).to have_received(:retreat).once
      end
    end

    # The end-of-hunt kill leaving the hunt's own combat-trainer running used
    # to end nothing: main ran the after scripts, the next hunt's before
    # scripts, buffs and room search, and only the next hunt's start found
    # the stuck copy, after another 190 s wait.
    context "when the hunt's own combat-trainer is still running after the end-of-hunt kill" do
      it 'ends every remaining hunt at once, as combat-trainer could not be stopped' do
        clock = bound_hunt_loop(buddy)
        stuck = Class.new do
          def running = true
          def stop = nil
        end.new
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = stuck }
        allow(buddy).to receive(:stop_script) # Lich's kill does not end it
        retreated_at = nil
        allow(DRC).to receive(:retreat) { retreated_at = clock.elapsed }
        break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(retreated_at).to eq(190)
        expect(buddy.instance_variable_get(:@stop_hunting)).to be(true)
        expect(buddy.instance_variable_get(:@stop_hunting_cause)).to eq(:combat_trainer_stuck)
        expect(buddy.instance_variable_get(:@combat_trainer_started)).to be(true) # on_death still stops it
        expect(buddy.hunt_stop_reason).to be_nil # the plugin's :break; the stop reason is the hunt's own
      end

      it 'leaves stop_hunting alone when combat-trainer exits after the stop' do
        clock = bound_hunt_loop(buddy)
        allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
        break_on_first_tick(clock)

        buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30))

        expect(buddy.instance_variable_get(:@stop_hunting)).to be_falsey
        expect(buddy.instance_variable_get(:@combat_trainer_started)).to be(false)
      end
    end
  end

  # ===========================================================================
  # find_hunting_room?: the :zone: list is a priority order
  # ===========================================================================

  describe '#find_hunting_room? zone order' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:echoes) { [] }
    let(:searched) { [] }
    let(:escorted) { [] }

    def search_result(result)
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        searched << rooms
        result
      end
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(
                                                custom_hunting_zones: { 'my_rats' => [7, 8] },
                                                hunting_buddies: [], hunting_nemesis: [],
                                                hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30
                                              ))
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1, 2], 'goblins' => [3, 4] })
      buddy.instance_variable_set(:@escort_zones, { 'ship' => { 'base' => 9, 'area' => 'ship_area', 'enter' => 'board' } })
      allow(buddy).to receive(:echo) { |message| echoes << message }
      allow(DRC).to receive(:message)
      allow(DRCT).to receive(:walk_to)
      allow(buddy).to receive(:run_blocking_script) { |name, args| escorted << [name, args] }
    end

    it 'pools the ordinary zones into one search, in list order' do
      search_result(true)

      expect(buddy.find_hunting_room?(%w[rats goblins], 851)).to be true
      expect(searched).to eq([[1, 2, 3, 4]])
      expect(escorted).to be_empty
    end

    it 'falls back to an escort zone only when the ordinary zones had no room' do
      search_result(false)

      expect(buddy.find_hunting_room?(%w[rats goblins ship], 851)).to be true
      expect(searched).to eq([[1, 2, 3, 4]])
      expect(escorted).to eq([['bescort', %w[ship_area board]]])
      expect(buddy.instance_variable_get(:@exit)).to eq(%w[ship_area exit])
      expect(echoes).not_to include('Unable to find hunting zone: ship')
    end

    it 'still searches ordinary zones listed after the escort zone' do
      search_result(true)

      expect(buddy.find_hunting_room?(%w[rats ship goblins], 851)).to be true
      expect(searched).to eq([[1, 2, 3, 4]])
      expect(escorted).to be_empty
      expect(buddy.instance_variable_get(:@exit)).to be_nil
    end

    it 'enters a leading escort zone without searching the zones after it' do
      search_result(true)

      expect(buddy.find_hunting_room?(%w[ship rats], 851)).to be true
      expect(searched).to be_empty
      expect(escorted).to eq([['bescort', %w[ship_area board]]])
    end

    it 'goes straight to the escort zone when the ordinary zones are unknown' do
      search_result(true)

      expect(buddy.find_hunting_room?(%w[nowhere ship], 851)).to be true
      expect(searched).to be_empty
      expect(echoes).to include('Unable to find hunting zone: nowhere')
    end

    it 'uses a custom_hunting_zones entry in place of the base zone' do
      search_result(true)

      buddy.find_hunting_room?(%w[my_rats goblins], 851)

      expect(searched).to eq([[7, 8, 3, 4]])
    end

    it 'treats a custom zone named like an escort zone as the custom zone' do
      buddy.instance_variable_get(:@settings).custom_hunting_zones['ship'] = [5, 6]
      search_result(true)

      expect(buddy.find_hunting_room?(%w[ship], 851)).to be true
      expect(searched).to eq([[5, 6]])
      expect(escorted).to be_empty
    end

    it 'searches the base zone\'s rooms for a custom entry that lists none' do
      buddy.instance_variable_get(:@settings).custom_hunting_zones['rats'] = []
      search_result(true)

      buddy.find_hunting_room?(%w[rats], 851)

      expect(searched).to eq([[1, 2]])
    end

    it 'still escorts into an escort zone whose custom entry lists no rooms' do
      buddy.instance_variable_get(:@settings).custom_hunting_zones['ship'] = []
      search_result(true)

      expect(buddy.find_hunting_room?(%w[ship], 851)).to be true
      expect(escorted).to eq([['bescort', %w[ship_area board]]])
    end

    it 'gives up, flagging the list for main to exit on, when no zone in the list has any rooms' do
      search_result(true)

      expect(buddy.find_hunting_room?(%w[nowhere], 851)).to be false
      expect(buddy.instance_variable_get(:@no_known_zone)).to be true
      expect(searched).to be_empty
    end

    it 'clears the unknown-zone flag on the next search' do
      search_result(true)
      buddy.find_hunting_room?(%w[nowhere], 851)

      expect(buddy.find_hunting_room?(%w[rats], 851)).to be true
      expect(buddy.instance_variable_get(:@no_known_zone)).to be false
    end

    it 'skips the hunt, without exiting, when the :zone: list is empty' do
      search_result(true)

      expect(buddy.find_hunting_room?([], 851)).to be false
      expect(searched).to be_empty
    end

    it 'reports a failed search when there is no escort zone to fall back on' do
      search_result(false)

      expect(buddy.find_hunting_room?(%w[rats], 851)).to be false
    end

    it 'does not fall back to the escort zone when hunting was stopped during the search' do
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        searched << rooms
        buddy.stop_hunting
        false
      end

      expect(buddy.find_hunting_room?(%w[rats ship], 851)).to be false
      expect(escorted).to be_empty
    end

    it 'forgets the previous hunt\'s escort zone when a plugin finds the room' do
      plugin = Object.new
      plugin.define_singleton_method(:find_room) { |*_| true }
      buddy.instance_variable_set(:@exit, %w[ship_area exit])
      HuntingBuddy.register_plugin(plugin)

      expect(buddy.find_hunting_room?(%w[rats], 851)).to be true
      expect(buddy.instance_variable_get(:@exit)).to be_nil
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end
  end

  # ===========================================================================
  # current_hunting_zone
  # ===========================================================================

  describe '#current_hunting_zone' do
    let(:buddy) { HuntingBuddy.allocate }

    before do
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1, 2], 'goblins' => [3, 4] })
      buddy.instance_variable_set(:@settings, OpenStruct.new(custom_hunting_zones: { 'my_spot' => [500, 501], 'goblins' => [600] }))
    end

    it 'names the base-hunting.yaml zone the room belongs to' do
      expect(buddy.current_hunting_zone(2)).to eq('rats')
    end

    it 'names the custom_hunting_zones zone the room belongs to' do
      expect(buddy.current_hunting_zone(501)).to eq('my_spot')
    end

    it 'uses the custom rooms, not the base rooms, for a zone the custom list overrides' do
      expect(buddy.current_hunting_zone(600)).to eq('goblins')
      expect(buddy.current_hunting_zone(3)).to be_nil
    end

    it 'returns nil for a room in no zone' do
      expect(buddy.current_hunting_zone(9999)).to be_nil
    end

    it 'works when custom_hunting_zones is not set' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(custom_hunting_zones: nil))

      expect(buddy.current_hunting_zone(3)).to eq('goblins')
    end
  end

  # ===========================================================================
  # main: a hunt dropped because no room was found says why
  # ===========================================================================
  #
  # The real #find_hunting_room? runs; only lich-5's DRCT.find_empty_room is
  # stubbed, returning false as it does once hunting_room_max_searches rounds
  # found no room. A hunt skipped this way is wound down like every other
  # skipped hunt: its before scripts ran, so its during scripts are stopped
  # and its after scripts run.

  describe '#main when the room search finds no room' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(
                                                sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: [],
                                                custom_hunting_zones: {}, hunting_buddies: [], hunting_nemesis: [],
                                                hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30
                                              ))
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1, 2], 'goblins' => [3, 4] })
      buddy.instance_variable_set(:@escort_zones, {})
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 851))
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs)
      allow(buddy).to receive_messages(need_boxes?: true, encumbered?: false)
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] }
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
      allow(buddy).to receive(:start_script) { |name, _args| events << [:start, name] }
      allow(buddy).to receive(:stop_script) { |name| events << [:stop, name] }
      allow(Script).to receive(:running?).and_return(false)
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:bput).with('stow feet', any_args).and_return('Stow what?')
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCT).to receive(:walk_to)
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        events << [:search, rooms]
        rooms != [1, 2] # every rats room is taken; the goblins have one free
      end
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
    end

    def run_main(*infos)
      buddy.instance_variable_set(:@hunting_info, infos)
      buddy.main
    end

    def messages = events.select { |event| event.first == :message }.map(&:last)

    it 'says the hunt was skipped because no hunting room was found, runs its after scripts, then sets up the next hunt' do
      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup'] },
               { :zone => 'goblins', 'args' => ['b'], 'before' => [], 'after' => [] })

      expect(events).to eq([
                             [:message, '***STATUS*** EXECUTE prep'],
                             [:run, 'prep', []],
                             [:search, [1, 2]],
                             [:message, '***STATUS*** Skipping hunt because no hunting room was found'],
                             [:message, '***STATUS*** EXECUTE wrapup'],
                             [:run, 'wrapup', []],
                             [:search, [3, 4]],
                             [:hunt, ['b']],
                             [:message, '***STATUS*** Returning to safe room: 851']
                           ])
    end

    it 'says the hunt was skipped because it has no :zone: list when the hunt names no zone, and runs its after scripts' do
      run_main({ 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup'] })

      expect(events).to eq([
                             [:message, '***STATUS*** EXECUTE prep'],
                             [:run, 'prep', []],
                             [:message, '***STATUS*** Skipping hunt because it has no :zone: list'],
                             [:message, '***STATUS*** EXECUTE wrapup'],
                             [:run, 'wrapup', []],
                             [:message, '***STATUS*** Returning to safe room: 851']
                           ])
    end

    it 'runs the before and after scripts, and no hunt, for a hunt whose :zone: list is empty' do
      run_main({ :zone => [], 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup'], :duration => 30 })

      expect(events.reject { |event| event.first == :message }).to eq([[:run, 'prep', []], [:run, 'wrapup', []]])
      expect(buddy).not_to have_received(:hunt)
    end

    it 'stops the during scripts before the after scripts when the search finds no room' do
      allow(Script).to receive(:running?) { |name| name == 'tendme' }

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'during' => ['tendme'], 'after' => ['wrapup'] })

      expect(events).to eq([
                             [:search, [1, 2]],
                             [:message, '***STATUS*** Skipping hunt because no hunting room was found'],
                             [:message, '***STATUS*** STOP tendme'],
                             [:stop, 'tendme'],
                             [:message, '***STATUS*** EXECUTE wrapup'],
                             [:run, 'wrapup', []],
                             [:message, '***STATUS*** Returning to safe room: 851']
                           ])
      expect(buddy).not_to have_received(:start_script)
    end

    # Only a next_hunt skip stops a combat-trainer someone else started; a
    # hunt skipped for any other reason leaves it running, as a moons or
    # encumbrance skip does.
    it 'leaves a combat-trainer already running alone when the search finds no room' do
      allow(Script).to receive(:running?) { |name| name == 'combat-trainer' }
      allow(buddy).to receive(:stop_combat_trainer).and_return(true)

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => ['wrapup'] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because no hunting room was found',
                              '***STATUS*** EXECUTE wrapup',
                              '***STATUS*** Returning to safe room: 851'])
      expect(buddy).not_to have_received(:stop_combat_trainer)
    end

    it 'says the hunt was skipped because it has no :zone: list when the list is empty' do
      run_main({ :zone => [], 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because it has no :zone: list',
                              '***STATUS*** Returning to safe room: 851'])
      expect(buddy).not_to have_received(:hunt)
    end

    it 'says no hunting room was found, and runs the after scripts, when a find_room plugin finds none' do
      plugin = Object.new
      plugin.define_singleton_method(:find_room) { |*_args| false }
      HuntingBuddy.register_plugin(plugin)

      run_main({ :zone => 'goblins', 'args' => ['a'], 'before' => [], 'after' => ['wrapup'] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because no hunting room was found',
                              '***STATUS*** EXECUTE wrapup',
                              '***STATUS*** Returning to safe room: 851'])
      expect(events).to include([:run, 'wrapup', []])
      expect(events).not_to include([:search, [3, 4]])
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'says no hunting room was found when a find_room plugin takes a hunt with no :zone: list and finds none' do
      plugin = Object.new
      plugin.define_singleton_method(:find_room) { |*_args| false }
      HuntingBuddy.register_plugin(plugin)

      run_main({ 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because no hunting room was found',
                              '***STATUS*** Returning to safe room: 851'])
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'says the hunt has no :zone: list when a find_room plugin passes on a hunt with no zone' do
      plugin = Object.new
      plugin.define_singleton_method(:find_room) { |*_args| nil }
      HuntingBuddy.register_plugin(plugin)

      run_main({ 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because it has no :zone: list',
                              '***STATUS*** Returning to safe room: 851'])
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    # A :zone: list that names no zone hunting-buddy knows is a yaml mistake:
    # the script still exits, but only once the hunt's before scripts have
    # been undone by its after scripts (its during scripts stopped first).
    it 'stops the during scripts and runs the after scripts before exiting when no zone in the :zone: list is known' do
      allow(Script).to receive(:running?) { |name| name == 'tendme' }

      expect do
        run_main({ :zone => 'nosuch', 'args' => ['a'], 'before' => ['prep'], 'during' => ['tendme'], 'after' => ['wrapup'] },
                 { :zone => 'goblins', 'args' => ['b'], 'before' => [], 'after' => [] })
      end.to raise_error(SystemExit)

      expect(events).to eq([
                             [:message, '***STATUS*** EXECUTE prep'],
                             [:run, 'prep', []],
                             [:message, 'Unable to look up any hunting rooms for your yaml-specified hunting :zone: list.'],
                             [:message, "Check your yaml syntax and ensure your :zone:'s name matches base-hunting.yaml or your custom zone name."],
                             [:message, '***STATUS*** STOP tendme'],
                             [:stop, 'tendme'],
                             [:message, '***STATUS*** EXECUTE wrapup'],
                             [:run, 'wrapup', []]
                           ])
    end

    it 'exits on an unknown :zone: list even when a next_hunt comes in during the search, running the after scripts once' do
      plugin = Object.new
      plugin.define_singleton_method(:find_room) do |hunting_buddy, *_args|
        hunting_buddy.next_hunt
        nil
      end
      HuntingBuddy.register_plugin(plugin)

      expect do
        run_main({ :zone => 'nosuch', 'args' => ['a'], 'before' => [], 'after' => ['wrapup'] },
                 { :zone => 'goblins', 'args' => ['b'], 'before' => [], 'after' => [] })
      end.to raise_error(SystemExit)

      expect(events.count([:run, 'wrapup', []])).to eq(1)
      expect(events).not_to include([:search, [3, 4]])
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
    end

    it 'does not carry a no-zone skip over to the next hunt whose search finds no room' do
      run_main({ 'args' => ['a'], 'before' => [], 'after' => [] },
               { :zone => 'rats', 'args' => ['b'], 'before' => [], 'after' => [] })

      expect(messages).to eq(['***STATUS*** Skipping hunt because it has no :zone: list',
                              '***STATUS*** Skipping hunt because no hunting room was found',
                              '***STATUS*** Returning to safe room: 851'])
    end

    it 'gives only the next_hunt reason when a next_hunt called the search off' do
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        buddy.next_hunt
        events << [:search, rooms]
        false
      end

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(messages).to eq([HuntingBuddy::NEXT_HUNT_SKIP_MESSAGE, '***STATUS*** Returning to safe room: 851'])
    end

    it 'gives only the stop reason when a stop_hunting called the search off' do
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        buddy.stop_hunting
        events << [:search, rooms]
        false
      end

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(messages).to eq(['***STATUS*** Stopping all hunting because manual intervention',
                              '***STATUS*** Returning to safe room: 851'])
    end
  end

  # ===========================================================================
  # main: a hunt that would stop for burgle at once is skipped before the walk
  # ===========================================================================
  #
  # The heat-off line is kept from one hunt to the next, so a hunt can start
  # with it already in. A hunt that stops for burgle would then walk in,
  # start combat-trainer and stop on its first tick; it is skipped before the
  # room search instead, like a hunt skipped for no moons or encumbrance, and
  # its after scripts (where the wiki's setup runs `burgle start`) run.

  describe '#main with the heat-off line already in' do
    include GameLineFeed

    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }
    let(:heat_off_line) do
      'A tingling on the back of your neck draws attention to itself by disappearing, ' \
        'making you believe the heat is off from your last break in.'
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(
                                                sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: [],
                                                custom_hunting_zones: {}, hunting_buddies: [], hunting_nemesis: [],
                                                hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30
                                              ))
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1, 2] })
      buddy.instance_variable_set(:@escort_zones, {})
      buddy.instance_variable_set(:@stop_to_burgle, false)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 851))
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs)
      allow(buddy).to receive_messages(need_boxes?: true, encumbered?: false)
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] }
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
      allow(Script).to receive(:running?).and_return(false)
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:bput).with('stow feet', any_args).and_return('Stow what?')
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCT).to receive(:walk_to)
      allow(DRCT).to receive(:find_empty_room) do |rooms, *_rest|
        events << [:search, rooms]
        true
      end
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      buddy.send(:watch_for_burgle_cooldown)
      deliver(heat_off_line)
    end

    def run_main(*infos)
      buddy.instance_variable_set(:@hunting_info, infos)
      buddy.main
    end

    it 'skips a hunt that stops for burgle before the room search, runs its after scripts, and hunts the next one' do
      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => ['burgle start'], 'stop_on_burgle_cooldown' => true },
               { :zone => 'rats', 'args' => ['b'], 'before' => [], 'after' => [], 'stop_on_burgle_cooldown' => true })

      expect(events).to eq([
                             [:message, "***STATUS*** Skipping hunt because it's burgle time"],
                             [:message, '***STATUS*** EXECUTE burgle start'],
                             [:run, 'burgle', ['start']],
                             [:search, [1, 2]],
                             [:hunt, ['b']],
                             [:message, '***STATUS*** Returning to safe room: 851']
                           ])
      expect(Flags['hunting-buddy-stop-to-burgle']).to be_falsey
    end

    it 'skips it when stop_to_burgle is set in the settings rather than in the hunt' do
      buddy.instance_variable_set(:@stop_to_burgle, true)

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(events.first).to eq([:message, "***STATUS*** Skipping hunt because it's burgle time"])
      expect(events).not_to include([:hunt, ['a']])
    end

    it 'hunts as usual, and keeps the line, when the hunt does not stop for burgle' do
      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => [] })

      expect(events).to include([:search, [1, 2]], [:hunt, ['a']])
      expect(Flags['hunting-buddy-stop-to-burgle']).to be_truthy
    end

    it 'hunts as usual when a burgle in the before scripts spent the line' do
      allow(buddy).to receive(:run_blocking_script) do |name, args = []|
        events << [:run, name, args]
        deliver('The heat has died down from your last caper.') if name == 'burgle'
      end

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => ['burgle start'], 'after' => [], 'stop_on_burgle_cooldown' => true })

      expect(events).to include([:search, [1, 2]], [:hunt, ['a']])
      expect(events).not_to include([:message, "***STATUS*** Skipping hunt because it's burgle time"])
    end

    it 'hunts as usual while a raised yiamura holds the hunt in its room' do
      allow(buddy).to receive(:yiamura_all_done?).and_return(false)

      run_main({ :zone => 'rats', 'args' => ['a'], 'before' => [], 'after' => [], 'stop_on_burgle_cooldown' => true })

      expect(events).to include([:hunt, ['a']])
    end
  end

  # ===========================================================================
  # main: staying in the room between hunts in the same zone
  # ===========================================================================

  describe '#main room search between hunts' do
    let(:buddy) { HuntingBuddy.allocate }

    # Runs two identical hunts while standing in `room` and returns how many
    # times hunting-buddy searched for a room (1 means it stayed for hunt 2).
    def searches_for(zones, room, custom, base_zones = { 'rats' => [1, 2], 'brewery' => [3, 4], 'brewery_alias' => [3, 4] }, on_search: nil)
      buddy.instance_variable_set(:@hunting_zones, base_zones)
      buddy.instance_variable_set(:@escort_zones, {})
      buddy.instance_variable_set(:@settings, OpenStruct.new(custom_hunting_zones: custom, sell_loot_skip_bank: true, safe_room: 1, cyclic_no_release: []))
      info = { :zone => zones, 'args' => [], 'before' => [], 'after' => [], 'during' => [] }
      buddy.instance_variable_set(:@hunting_info, [info.dup, info.dup])
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: room))
      %i[check_bundling_rope check_prehunt_buffs hunt execute_actions execute_nonblocking_actions stop_actions].each { |m| allow(buddy).to receive(m) }
      allow(buddy).to receive_messages(encumbered?: false, should_stop_for_high_skills?: false, get_skills_below_low_threshold: [])
      allow(DRC).to receive(:bput).and_return('Stow what?')
      allow(DRC).to receive(:message)
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCT).to receive(:walk_to)
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      count = 0
      allow(buddy).to receive(:find_hunting_room?) do
        on_search&.call
        count += 1
      end
      buddy.main
      count
    end

    it 'stays in a custom zone room' do
      expect(searches_for(['my_spot'], 500, { 'my_spot' => [500] })).to eq(1)
    end

    it 'stays in a base zone room that a differently named custom zone also lists' do
      expect(searches_for(['brewery'], 3, { 'my_brewery' => [3] })).to eq(1)
    end

    it 'stays in a room that belongs to two base zones, whichever the hunt names' do
      expect(searches_for(['brewery_alias'], 3, {})).to eq(1)
      expect(searches_for(['brewery'], 3, {})).to eq(1)
    end

    it 'uses the base rooms for a custom entry with no rooms (nil or an empty list)' do
      expect(searches_for(['brewery'], 3, { 'brewery' => nil })).to eq(1)
      expect(searches_for(['brewery'], 3, { 'brewery' => [] })).to eq(1)
    end

    it 'stays when two custom zones overlap and the hunt names the second' do
      expect(searches_for(['spot_b'], 500, { 'spot_a' => [500, 501], 'spot_b' => [500] })).to eq(1)
    end

    it 'uses a custom zone\'s rooms, not the base zone\'s, when it overrides a base zone' do
      base = { 'goblins' => [3, 4] }
      expect(searches_for(['goblins'], 3, { 'goblins' => [600] }, base)).to eq(2)
      expect(searches_for(['goblins'], 600, { 'goblins' => [600] }, base)).to eq(1)
    end

    it 'stays when the room is in any of the hunt\'s zones, not just the first' do
      expect(searches_for(%w[rats brewery], 3, {})).to eq(1)
    end

    it 'treats a custom zone written as a single room id as a one-room zone' do
      expect(searches_for(['my_spot'], 1234, { 'my_spot' => 1234 })).to eq(1)
    end

    it 'does not take the escort out again when the next hunt stays put after an escort hunt' do
      exits = []
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| exits << args if name == 'bescort' }
      enter_escort = -> { buddy.instance_variable_set(:@exit, %w[manor exit]) }

      expect(searches_for(['my_spot'], 500, { 'my_spot' => [500] }, on_search: enter_escort)).to eq(1)
      expect(exits).to eq([%w[manor exit]])
    end

    it 'searches again when the next hunt is in a zone you are not in' do
      expect(searches_for(['rats'], 3, {})).to eq(2)
    end
  end

  # ===========================================================================
  # Learning-rate thresholds behind stop_on / stop_on_low
  # ===========================================================================

  describe 'low learning-rate threshold' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:skills) { %w[Locksmithing Forging Outfitting] }

    before do
      buddy.instance_variable_set(:@stop_on_low_threshold, 2)
      allow(DRSkill).to receive(:getskillset).and_return('Lore')
      allow(DRSkill).to receive(:getxp) { |skill| { 'Locksmithing' => 1, 'Forging' => 12, 'Outfitting' => 2 }.fetch(skill) }
    end

    it 'stops when any listed skill is at or below the threshold' do
      expect(buddy.should_stop_for_low_skills?(skills)).to be true
    end

    it 'treats a blank stop_on_low (nil or an empty string) as no skills' do
      expect(buddy.get_skills_below_low_threshold(nil)).to eq([])
      expect(buddy.get_skills_below_low_threshold('')).to eq([])
    end

    it 'names only the skills that dropped when the hunt loop stops for them' do
      messages = []
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
      allow(buddy).to receive_messages(fput: nil, yiamura_all_done?: true)
      bound_hunt_loop(buddy)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], stop_on_low_skills: [skills]))

      expect(messages).to include('***STATUS*** Stopping because skills dropped below learning threshold: Locksmithing, Outfitting')
    ensure
      $COMBAT_TRAINER = nil
    end

    it 'lists the stop_on skills as plain text when the hunt loop stops for them' do
      messages = []
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
      allow(buddy).to receive_messages(fput: nil, yiamura_all_done?: true)
      bound_hunt_loop(buddy)

      allow(buddy).to receive(:should_stop_for_high_skills?).and_return(true)
      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], stop_on_high_skills: [%w[Evasion Tactics]]))

      expect(messages).to include('***STATUS*** Stopping because skills reached learning threshold: Evasion, Tactics')
    ensure
      $COMBAT_TRAINER = nil
    end
  end

  describe '#main skipping a hunt for its skills' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:messages) { [] }

    def run_main(info)
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: true, safe_room: 1, cyclic_no_release: []))
      buddy.instance_variable_set(:@hunting_info, [{ :zone => 'rats', 'args' => [], 'before' => [], 'after' => [], 'during' => [] }.merge(info)])
      buddy.instance_variable_set(:@stop_on_low_threshold, 2)
      buddy.instance_variable_set(:@stop_on_high_threshold, 32)
      %i[check_bundling_rope check_prehunt_buffs hunt execute_actions execute_nonblocking_actions stop_actions].each { |m| allow(buddy).to receive(m) }
      allow(buddy).to receive_messages(encumbered?: false, find_hunting_room?: true)
      allow(DRC).to receive(:bput).and_return('Stow what?')
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(DRCT).to receive(:walk_to)
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      allow(DRSkill).to receive(:getskillset).and_return('Lore')
      allow(DRSkill).to receive(:getxp) { |skill| { 'Locksmithing' => 1, 'Forging' => 12, 'Evasion' => 34, 'Parry Ability' => 33 }.fetch(skill) }
      buddy.main
    end

    it 'names only the stop_on_low skills that dropped' do
      run_main('stop_on_low' => %w[Locksmithing Forging])

      expect(messages).to include('***STATUS*** Skipping hunt because skills dropped below learning threshold: Locksmithing')
      expect(buddy).not_to have_received(:hunt)
    end

    it 'hunts normally with stop_on_low set to an empty string' do
      run_main('stop_on_low' => '')

      expect(buddy).to have_received(:hunt)
    end

    it 'lists the stop_on skills as plain text' do
      run_main('stop_on' => ['Evasion', 'Parry Ability'])

      expect(messages).to include('***STATUS*** Skipping hunt because skills reached learning threshold: Evasion, Parry Ability')
    end
  end

  describe 'high learning-rate threshold' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:skills) { ['Small Edged', 'Parry Ability'] }

    before do
      buddy.instance_variable_set(:@stop_on_high_threshold, 32)
      allow(DRSkill).to receive(:getskillset).and_return('Weapon')
    end

    def learning(rates)
      allow(DRSkill).to receive(:getxp) { |skill| rates.fetch(skill) }
    end

    it 'counts a skill sitting exactly at the threshold as done for the stop check' do
      learning('Small Edged' => 32, 'Parry Ability' => 32)

      expect(buddy.should_stop_for_high_skills?(skills)).to be true
    end

    it 'keeps hunting while any listed skill is below the threshold' do
      learning('Small Edged' => 32, 'Parry Ability' => 10)

      expect(buddy.should_stop_for_high_skills?(skills)).to be false
    end

    it 'lists only the skills still below the threshold as being waited on' do
      learning('Small Edged' => 32, 'Parry Ability' => 10)

      expect(buddy.get_skills_below_high_threshold(skills)).to eq(['Parry Ability'])
    end

    it 'leaves "waiting on" out of the status line when no skill is still short' do
      learning('Small Edged' => 34, 'Parry Ability' => 32)
      messages = []
      buddy.instance_variable_set(:@settings, OpenStruct.new(health_threshold: 0, stop_hunting_if_bleeding: false))
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message) { |message| messages << message }
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) { $COMBAT_TRAINER = Class.new { def running = !@stopped; def stop = (@stopped = true) }.new }
      # Skills are done but a raised yiamura keeps the hunt going.
      allow(buddy).to receive_messages(fput: nil, encumbered?: false, yiamura_all_done?: false)
      bound_hunt_loop(buddy)
      stopper = Object.new
      stopper.define_singleton_method(:hunt_tick) { |_buddy, counter:| :break if counter.positive? }
      HuntingBuddy.register_plugin(stopper)

      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], duration: 30, stop_on_high_skills: skills))
      buddy.hunt(HuntingBuddy::HuntPlan.new(args: [], stop_on_high_skills: skills))

      expect(messages).to include('***STATUS*** 30 minutes of hunting remaining', '***STATUS*** 0 minutes of hunting')
      expect(messages.grep(/waiting on/)).to be_empty
    ensure
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    it 'waits on nothing once the stop check is satisfied' do
      learning('Small Edged' => 34, 'Parry Ability' => 32)

      expect(buddy.get_skills_below_high_threshold(skills)).to be_empty
    end
  end

  # ===========================================================================
  # main: the per-hunt sequence (characterization)
  # ===========================================================================

  describe '#main' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }
    let(:running) { [] }

    def hunt_info(overrides = {})
      { :zone => 'rats', :duration => 30, 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup x'], 'during' => ['tendme'] }.merge(overrides)
    end

    def run_main(*infos)
      buddy.instance_variable_set(:@hunting_info, infos)
      buddy.main
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: []))
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs)
      allow(buddy).to receive_messages(need_boxes?: true, encumbered?: false, in_hunting_zone?: true)
      allow(buddy).to receive(:find_hunting_room?) { |zones, *_| events << [:find_room, zones] && true }
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] }
      allow(buddy).to receive(:start_script) { |name, _args| events << [:start, name] && running << name }
      allow(buddy).to receive(:stop_script) { |name| events << [:stop, name] && running.delete(name) }
      allow(Script).to receive(:running?) { |name| running.include?(name) }
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:retreat) { events << [:retreat] }
      allow(DRC).to receive(:bput).with('stow feet', any_args).and_return('Stow what?')
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCMM).to receive(:moons_visible?).and_return(true)
      allow(DRCT).to receive(:walk_to)
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
    end

    def without_messages = events.reject { |event| event.first == :message }

    it 'runs before, finds a room, runs during around the hunt, then after' do
      run_main(hunt_info)

      expect(without_messages).to eq([
                                       [:run, 'prep', []], [:find_room, ['rats']], [:start, 'tendme'],
                                       [:hunt, ['a']], [:stop, 'tendme'], [:run, 'wrapup', ['x']]
                                     ])
    end

    it 'skips the room search for a later hunt that starts in the zone you are already in' do
      run_main(hunt_info, hunt_info('args' => ['b']))

      expect(events.count { |event| event.first == :find_room }).to eq(1)
      expect(events).to include([:hunt, ['b']])
    end

    it 'skips a boxes hunt without running any actions when you have enough boxes' do
      allow(buddy).to receive(:need_boxes?).and_return(false)

      run_main(hunt_info('boxes' => true))

      expect(without_messages).to be_empty
      expect(events).to include([:message, '***STATUS*** Skipping hunt because have enough boxes'])
    end

    it 'runs before and after, but not the hunt, when there are no moons' do
      allow(DRCMM).to receive(:moons_visible?).and_return(false)

      run_main(hunt_info('moons' => true))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
    end

    it 'runs before and after, but not the hunt, when too encumbered' do
      allow(buddy).to receive(:encumbered?).and_return(true)

      run_main(hunt_info('stop_on_encumbrance' => 3))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
    end

    it 'runs before and after, but not the hunt, when no hunting room is found' do
      allow(buddy).to receive(:find_hunting_room?).and_return(false)

      run_main(hunt_info)

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
    end

    it 'stops all hunting, running after, when stop_hunting was called during an earlier hunt' do
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stop_hunting }

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).not_to include([:hunt, ['b']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
      expect(without_messages.last).to eq([:run, 'second-after', []])
    end

    it 'retreats, stops tendme and runs the next hunt\'s after scripts when a hunt ended bleeding' do
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stopped_for_bleeding = true }
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']), hunt_info('args' => ['b'], 'during' => ['second-during'], 'after' => ['second-after']))

      after_first = events.drop_while { |event| event != [:message, '***STATUS*** Stopping all hunting because bleeding'] }
      expect(after_first.reject { |e| e.first == :message }).to eq([[:retreat], [:stop, 'tendme'], [:run, 'second-after', []]])
      expect(events).not_to include([:hunt, ['b']])
      expect(events.count([:run, 'prep', []])).to eq(1)
    end

    # After a safety Vanish the after scripts run only once the character has
    # left: a 'khri stop' in them ended the Vanish in the hunting room, 1.6 s
    # before the walk out (in-game canary, Barrask 2026-12-13 20:17:02).
    describe 'after scripts following a safety Vanish' do
      before { allow(DRCT).to receive(:walk_to) { |room| events << [:walk, room] } }

      after { $COMBAT_TRAINER = nil }

      def unseen_after_vanish(unseen)
        Class.new { define_method(:hidden_after_vanish?) { unseen } }.new
      end

      it 'walks to the safe room first, then runs the after scripts, while still unseen' do
        allow(buddy).to receive(:hunt) do |plan|
          events << [:hunt, plan.args]
          $COMBAT_TRAINER = unseen_after_vanish(true)
          buddy.stop_hunting(:ct_vanish)
        end

        run_main(hunt_info('after' => ['khri-stop']))

        order = without_messages.select { |event| [:walk, :run].include?(event.first) }
        expect(order.index([:walk, 851])).to be < order.index([:run, 'khri-stop', []])
        expect(events).to include([:message, '***STATUS*** Leaving for the safe room before the after scripts: still unseen after a Vanish'])
      end

      it 'runs the after scripts in the hunting room, then walks, when no Vanish left the character unseen' do
        allow(buddy).to receive(:hunt) do |plan|
          events << [:hunt, plan.args]
          $COMBAT_TRAINER = unseen_after_vanish(false)
        end

        run_main(hunt_info('after' => ['khri-stop']))

        order = without_messages.select { |event| [:walk, :run].include?(event.first) }
        expect(order.index([:run, 'khri-stop', []])).to be < order.index([:walk, 851])
        expect(events.map(&:last)).not_to include(a_string_matching(/Leaving for the safe room/))
      end

      it 'walks to the safe room before the after scripts of a bleed stop while still unseen' do
        allow(buddy).to receive(:hunt) do |plan|
          events << [:hunt, plan.args]
          $COMBAT_TRAINER = unseen_after_vanish(true)
          buddy.stopped_for_bleeding = true
        end

        run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

        order = without_messages.select { |event| [:walk, :run].include?(event.first) }
        expect(order.index([:walk, 851])).to be < order.index([:run, 'second-after', []])
      end
    end

    # a bleed stop after a safety Vanish keeps the thief hidden, like the
    # after-hunt retreat does.
    it 'skips the bleed retreat, and says why, while combat-trainer reports the character unseen after a Vanish' do
      $COMBAT_TRAINER = Class.new { def hidden_after_vanish? = true }.new
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stopped_for_bleeding = true }

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).not_to include([:retreat])
      expect(events).to include([:message, 'Not retreating: still unseen after a Vanish.'])
      expect(events).not_to include([:hunt, ['b']])
      expect(without_messages.last).to eq([:run, 'second-after', []])
    ensure
      $COMBAT_TRAINER = nil
    end

    it 'still retreats on a bleed stop when combat-trainer reports the character seen' do
      $COMBAT_TRAINER = Class.new { def hidden_after_vanish? = false }.new
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stopped_for_bleeding = true }

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events.count([:retreat])).to eq(1)
      expect(events).not_to include([:message, 'Not retreating: still unseen after a Vanish.'])
    ensure
      $COMBAT_TRAINER = nil
    end

    # combat-trainer's :bleeding stop comes in through stop_hunting;
    # with hunting-buddy's own bleed check on (the same
    # stop_hunting_if_bleeding key) stopped_for_bleeding is set too. The
    # stop path is checked first, so it must wind down as a bleed stop:
    # retreat, stop tendme, then the next hunt's after scripts.
    it 'ends all hunting as a bleed stop (retreat, tendme stop) after a :bleeding stop_hunting that also left stopped_for_bleeding' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting(:bleeding)
        buddy.stopped_for_bleeding = true
      end
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']), hunt_info('args' => ['b'], 'during' => ['second-during'], 'after' => ['second-after']))

      after_first = events.drop_while { |event| event != [:message, '***STATUS*** Stopping all hunting because bleeding'] }
      expect(after_first.reject { |e| e.first == :message }).to eq([[:retreat], [:stop, 'tendme'], [:run, 'second-after', []]])
      expect(events).not_to include([:hunt, ['b']])
      expect(events).not_to include([:message, '***STATUS*** Stopping all hunting because you are bleeding'])
      expect(events.count([:retreat])).to eq(1)
    end

    # a :bleeding stop_hunting alone (combat-trainer's bleed stop with
    # hunting-buddy's own check off, as the deprecated safety_exit_on_bleeding
    # alone leaves it) winds down as a bleed stop too.
    it 'ends all hunting as a bleed stop (retreat, tendme stop) after a :bleeding stop_hunting with stopped_for_bleeding unset' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting(:bleeding)
      end
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']), hunt_info('args' => ['b'], 'during' => ['second-during'], 'after' => ['second-after']))

      after_first = events.drop_while { |event| event != [:message, '***STATUS*** Stopping all hunting because bleeding'] }
      expect(after_first.reject { |e| e.first == :message }).to eq([[:retreat], [:stop, 'tendme'], [:run, 'second-after', []]])
      expect(events).not_to include([:hunt, ['b']])
    end

    # a stop with any other cause keeps the plain stop path, with no
    # retreat, even when you happen to be bleeding by then.
    it 'keeps the plain stop path, without a retreat, for a stop_hunting with another cause' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting(:ct_vanish)
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).to include([:message, '***STATUS*** Stopping all hunting because combat-trainer stopped to escape with Khri Vanish'])
      expect(events).not_to include([:retreat])
      expect(without_messages.last).to eq([:run, 'second-after', []])
    end

    # #main checks for a bleed stop only at the top of the next hunt.
    # When the bleed ended the last (or only) hunt, its loop just ends, so
    # tendme must still be stopped (and the bleed line said) before the walk
    # to the safe room. The hunt itself has already retreated and run its
    # after scripts, so neither is repeated.
    it 'stops tendme and says so before the safe-room walk when a combat-trainer :bleeding stop ends the only hunt' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting(:bleeding)
        buddy.stopped_for_bleeding = true
      end
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']))

      expect(events.reject { |event| event.first == :message && event.last.match?(/EXECUTE|STOP /) }).to eq([
                                                                                                              [:run, 'prep', []], [:find_room, ['rats']], [:start, 'perf'], [:hunt, ['a']],
                                                                                                              [:stop, 'perf'], [:run, 'wrapup', ['x']],
                                                                                                              [:message, '***STATUS*** Stopping all hunting because bleeding'], [:stop, 'tendme'],
                                                                                                              [:message, '***STATUS*** Returning to safe room: 851']
                                                                                                            ])
    end

    it 'stops tendme before the safe-room walk when a :bleeding stop_hunting alone ends the last of two hunts' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting(:bleeding) if plan.args == ['b']
      end
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']), hunt_info('args' => ['b'], 'during' => ['second-during'], 'after' => ['second-after']))

      tail = events.drop_while { |event| event != [:hunt, ['b']] }
                   .reject { |event| event.first == :message && event.last.match?(/EXECUTE|STOP /) }
      expect(tail).to eq([
                           [:hunt, ['b']], [:stop, 'second-during'], [:run, 'second-after', []],
                           [:message, '***STATUS*** Stopping all hunting because bleeding'], [:stop, 'tendme'],
                           [:message, '***STATUS*** Returning to safe room: 851']
                         ])
    end

    it "stops tendme before the safe-room walk when hunting-buddy's own bleed check ends the only hunt" do
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stopped_for_bleeding = true }
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']))

      expect(events.last(3)).to eq([
                                     [:message, '***STATUS*** Stopping all hunting because bleeding'], [:stop, 'tendme'],
                                     [:message, '***STATUS*** Returning to safe room: 851']
                                   ])
      expect(events).not_to include([:retreat])
    end

    it 'winds a bleed stop down once when the next hunt already wound it down at its top' do
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stop_hunting(:bleeding) }
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']), hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events.count([:message, '***STATUS*** Stopping all hunting because bleeding'])).to eq(1)
      expect(events.count([:stop, 'tendme'])).to eq(1)
    end

    it 'leaves tendme running when a stop with another cause ends the only hunt' do
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stop_hunting(:ct_vanish) }
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']))

      expect(events).not_to include([:stop, 'tendme'])
      expect(events).not_to include([:message, '***STATUS*** Stopping all hunting because bleeding'])
    end

    # #hunt ends all hunting with stop_hunting's flag and the
    # :combat_trainer_stopped cause when the combat-trainer script is gone
    # (see '#hunt waits for combat-trainer'); main then ends every remaining
    # hunt the way it does for a manual stop, saying why.
    it 'ends every remaining hunt after combat-trainer stopped: this hunt\'s after, then the next hunt\'s after, and no later hunt' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting
        buddy.instance_variable_set(:@stop_hunting_cause, :combat_trainer_stopped) # as #hunt leaves it
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']), hunt_info('args' => ['c'], 'after' => ['third-after']))

      expect(events).not_to include([:hunt, ['b']])
      expect(without_messages.drop_while { |event| event != [:hunt, ['a']] })
        .to eq([[:hunt, ['a']], [:stop, 'tendme'], [:run, 'wrapup', ['x']], [:run, 'second-after', []]])
      stop_all = events.index([:message, '***STATUS*** Stopping all hunting because combat-trainer is not running'])
      expect(stop_all).to be > events.index([:run, 'wrapup', ['x']])
      expect(stop_all).to be < events.index([:run, 'second-after', []])
      expect(events).not_to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    # A stop for being too injured to search (the room search sets that
    # cause) says so, not manual intervention or combat-trainer.
    it 'says you are too injured when all hunting stopped because the room search found you too injured' do
      allow(buddy).to receive(:find_hunting_room?) do |zones, *_|
        events << [:find_room, zones]
        buddy.stop_hunting
        buddy.instance_variable_set(:@stop_hunting_cause, :too_injured) # as the room search leaves it
        true
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).to include([:message, '***STATUS*** Stopping all hunting because you are too injured to hunt'])
      expect(events.flatten.grep(/combat-trainer is not running|manual intervention/)).to be_empty
    end

    # #hunt leaves :combat_trainer_stuck when a combat-trainer already
    # running at hunt start outlived its kill; the rest of the hunts end
    # saying that, not that combat-trainer is not running.
    it 'says combat-trainer could not be stopped when an earlier copy outlived its kill' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting
        buddy.instance_variable_set(:@stop_hunting_cause, :combat_trainer_stuck) # as #hunt leaves it
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).not_to include([:hunt, ['b']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because combat-trainer could not be stopped'])
    end

    it 'says Lich refused to start combat-trainer when #hunt gave up on its start' do
      allow(buddy).to receive(:hunt) do |plan|
        events << [:hunt, plan.args]
        buddy.stop_hunting
        buddy.instance_variable_set(:@stop_hunting_cause, :combat_trainer_refused) # as #hunt leaves it
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).not_to include([:hunt, ['b']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because Lich refused to start combat-trainer'])
    end

    it 'runs before and after, but not the hunt, when the stop_on skills are already done' do
      allow(buddy).to receive(:should_stop_for_high_skills?).and_return(true)

      run_main(hunt_info('stop_on' => ['Evasion']))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
    end

    it 'runs before and after, but not the hunt, when a stop_on_low skill has dropped' do
      allow(buddy).to receive(:get_skills_below_low_threshold).and_return(['Forging'])

      run_main(hunt_info('stop_on_low' => ['Forging']))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
    end

    it 'restocks first unless sell_loot_skip_bank is set' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: false, safe_room: 851, cyclic_no_release: []))

      run_main(hunt_info)

      expect(without_messages.first).to eq([:run, 'restock', []])
    end

    it 'casts prehunt buffs before looking for a room and releases cyclics after the hunt' do
      allow(buddy).to receive(:check_prehunt_buffs) { events << [:buffs] }
      allow(DRCA).to receive(:release_cyclics) { events << [:release] }

      run_main(hunt_info)

      expect(without_messages).to eq([
                                       [:run, 'prep', []], [:buffs], [:find_room, ['rats']], [:start, 'tendme'],
                                       [:hunt, ['a']], [:stop, 'tendme'], [:release], [:run, 'wrapup', ['x']]
                                     ])
    end

    it 'releases every cyclic after the hunt when cyclic_no_release is left empty' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: nil))
      allow(DRCA).to receive(:release_cyclics) { |spared| spared.include?('Ghost Shroud') }

      expect { run_main(hunt_info) }.not_to raise_error

      expect(DRCA).to have_received(:release_cyclics).with([]).once
      expect(without_messages.last).to eq([:run, 'wrapup', ['x']])
    end

    it 'does not run a scalar action string, as before' do
      expect { run_main(hunt_info('before' => 'prep now')) }.to raise_error(NoMethodError)
    end

    it 'treats only a missing action list as empty: a scalar or false still fails in every runner' do
      ['prep now', false].each do |bad|
        expect { buddy.execute_actions(bad) }.to raise_error(NoMethodError)
        expect { buddy.execute_nonblocking_actions(bad) }.to raise_error(NoMethodError)
        expect { buddy.stop_actions(bad) }.to raise_error(NoMethodError)
      end
      expect { buddy.execute_actions(nil) }.not_to raise_error
    end

    it 'treats a hunt with no before, during or after keys as having none' do
      run_main({ :zone => 'rats', :duration => 30, 'args' => [] })

      expect(without_messages).to eq([[:find_room, ['rats']], [:hunt, []]])
    end

    it 'retreats and stops all hunting when the room search finds you bleeding' do
      allow(buddy).to receive(:find_hunting_room?) { buddy.stopped_for_bleeding = true }
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']))

      expect(events).not_to include([:hunt, ['a']])
      expect(events.drop_while { |event| event != [:message, '***STATUS*** Stopping all hunting because bleeding'] }.reject { |e| e.first == :message })
        .to eq([[:retreat], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
      expect(without_messages).to eq([[:run, 'prep', []], [:retreat], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
    end

    it 'picks up everything at your feet after the hunt' do
      replies = ['You pick up a rock.', 'You pick up a stick.', 'Stow what?']
      allow(DRC).to receive(:bput).with('stow feet', any_args) { replies.shift }

      run_main(hunt_info)

      expect(DRC).to have_received(:bput).with('stow feet', any_args).exactly(3).times
    end

    it 'leaves an escort zone after the hunt' do
      allow(buddy).to receive(:find_hunting_room?) { buddy.instance_variable_set(:@exit, %w[ship_area exit]) }

      run_main(hunt_info)

      expect(events).to include([:run, 'bescort', %w[ship_area exit]])
    end

    it 'returns to the safe room and re-wears the combat gear set at the end' do
      gear = double(wear_equipment_set?: true)
      allow(EquipmentManager).to receive(:new).and_return(gear)

      run_main(hunt_info)

      expect(DRCT).to have_received(:walk_to).with(851)
      expect(gear).to have_received(:wear_equipment_set?).with('standard')
    end

    context 'across several hunts' do
      # A skip moves on to the next hunt; a stop ends all hunting.
      before do
        allow(buddy).to receive_messages(in_hunting_zone?: false, should_stop_for_high_skills?: false,
                                         get_skills_below_low_threshold: [])
      end

      {
        'boxes'       => [{ 'boxes' => true }, ->(b) { allow(b).to receive(:need_boxes?).and_return(false, true) }],
        'moons'       => [{ 'moons' => true }, ->(_b) { allow(DRCMM).to receive(:moons_visible?).and_return(false, true) }],
        'encumbrance' => [{ 'stop_on_encumbrance' => 3 }, ->(b) { allow(b).to receive(:encumbered?).and_return(true, false) }],
        'stop_on'     => [{ 'stop_on' => ['Evasion'] }, ->(b) { allow(b).to receive(:should_stop_for_high_skills?).and_return(true, false) }],
        'stop_on_low' => [{ 'stop_on_low' => ['Forging'] }, ->(b) { allow(b).to receive(:get_skills_below_low_threshold).and_return(['Forging'], []) }],
        'no room'     => [{}, ->(b) { calls = 0; allow(b).to receive(:find_hunting_room?) { |z, *_| events << [:find_room, z]; (calls += 1) > 1 } }],
      }.each do |kind, (override, setup)|
        it "goes on to the next hunt after a #{kind} skip" do
          instance_exec(buddy, &setup)
          run_main(hunt_info(override), hunt_info('args' => ['b']))
          expect(events).not_to include([:hunt, ['a']])
          expect(events).to include([:hunt, ['b']])
        end
      end

      it 'runs no later hunt\'s after scripts once manual stop has ended hunting' do
        allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stop_hunting }
        run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']), hunt_info('args' => ['c'], 'after' => ['third-after']))
        expect(events).not_to include([:run, 'third-after', []])
      end

      it 'retreats once and runs no later hunt\'s after scripts once a hunt ended bleeding' do
        allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] && buddy.stopped_for_bleeding = true }
        run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']), hunt_info('args' => ['c'], 'after' => ['third-after']))
        expect(events.count([:retreat])).to eq(1)
        expect(events).not_to include([:run, 'third-after', []])
      end

      it 'starts no later hunt once the room search found you bleeding' do
        allow(buddy).to receive(:find_hunting_room?) { |z, *_| events << [:find_room, z]; buddy.stopped_for_bleeding = true }
        run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))
        expect(events.count { |e| e.first == :find_room }).to eq(1)
        expect(events).not_to include([:run, 'second-after', []])
      end
    end
  end

  # ===========================================================================
  # The combat gear set before walking out to a hunt
  # ===========================================================================
  #
  # A repair run that stopped with items still at the repairer left the
  # hauberk and shield off; combat-trainer's EquipmentManager said "MISSING
  # EQUIPMENT" and the hunt went ahead. main now puts the set on, and ends all
  # hunting when part of it can't be worn, before the room search walks out.
  describe '#main and the combat gear set' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }
    let(:running) { [] }
    let(:gear) { double('EquipmentManager') }

    def hunt_info(overrides = {})
      { :zone => 'rats', :duration => 30, 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup x'], 'during' => ['tendme'] }.merge(overrides)
    end

    def run_main(*infos)
      buddy.instance_variable_set(:@hunting_info, infos)
      buddy.main
    end

    def without_messages = events.reject { |event| event.first == :message }

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: [],
                                                             gear_sets: { 'standard' => ['ka\'hurst hauberk', 'morgawr shield'] }))
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs)
      allow(buddy).to receive_messages(need_boxes?: true, encumbered?: false, in_hunting_zone?: true)
      allow(buddy).to receive(:find_hunting_room?) { |zones, *_| events << [:find_room, zones] && true }
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] }
      allow(buddy).to receive(:start_script) { |name, _args| events << [:start, name] && running << name }
      allow(buddy).to receive(:stop_script) { |name| events << [:stop, name] && running.delete(name) }
      allow(Script).to receive(:running?) { |name| running.include?(name) }
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:retreat) { events << [:retreat] }
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCT).to receive(:walk_to) { |room| events << [:walk, room] }
      allow(EquipmentManager).to receive(:new).and_return(gear)
      # The settings for a hunt's args: hunting-buddy's own, unless an
      # example gives that hunt's settings file its own.
      allow(buddy).to receive(:get_settings) { |args| hunt_settings.fetch(Array(args), buddy.instance_variable_get(:@settings)) }
    end

    let(:hunt_settings) { {} }

    it 'puts the set on before the room search, then hunts' do
      allow(gear).to receive(:wear_equipment_set?) { |set| events << [:wear, set] && true }

      run_main(hunt_info)

      expect(without_messages.first(3)).to eq([[:run, 'prep', []], [:wear, 'standard'], [:find_room, ['rats']]])
      expect(events).to include([:hunt, ['a']])
    end

    it 'ends all hunting without searching for a room or hunting when part of the set is not worn' do
      allow(gear).to receive(:wear_equipment_set?) { |set| events << [:wear, set] && false }

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(events).to include([:message, '***STATUS*** Stopping all hunting because your combat gear set is not all worn'])
      expect(events.map(&:first)).not_to include(:find_room, :hunt, :start)
      # main's usual return to the safe room, which wears the set again, follows.
      expect(without_messages).to eq([[:run, 'prep', []], [:wear, 'standard'], [:run, 'wrapup', ['x']], [:walk, 851], [:wear, 'standard']])
    end

    it 'reports the hunt as stopped for :missing_gear' do
      allow(gear).to receive(:wear_equipment_set?).and_return(false)

      run_main(hunt_info)

      expect(buddy.send(:stop_hunting_reason)).to eq(:missing_gear)
    end

    it 'does not wear the set again for a later hunt in the zone it is already in' do
      allow(gear).to receive(:wear_equipment_set?) { |set| events << [:wear, set] && true }

      run_main(hunt_info, hunt_info('args' => ['b']))

      before_return = events.take_while { |event| event != [:walk, 851] }
      expect(before_return.count { |event| event.first == :wear }).to eq(1)
      expect(events).to include([:hunt, ['b']])
    end

    it 'checks again before walking out to a later hunt in another zone, and stops there when gear went missing' do
      worn = [true, false]
      allow(gear).to receive(:wear_equipment_set?) { |set| events << [:wear, set] && worn.shift }
      allow(buddy).to receive(:in_hunting_zone?) { |zones| zones != ['goblins'] }

      run_main(hunt_info, hunt_info(:zone => 'goblins', 'args' => ['b'], 'after' => ['second-after']))

      expect(events).to include([:hunt, ['a']])
      expect(events).not_to include([:hunt, ['b']])
      expect(events).not_to include([:find_room, ['goblins']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because your combat gear set is not all worn'])
      expect(without_messages.take_while { |event| event != [:walk, 851] }.last).to eq([:run, 'second-after', []])
    end

    it 'treats a nil from wear_equipment_set? as gear not worn' do
      allow(gear).to receive(:wear_equipment_set?).and_return(nil)

      run_main(hunt_info)

      expect(events.map(&:first)).not_to include(:find_room, :hunt)
    end

    it 'lets a stop that came in first be the reason given, not the gear' do
      allow(gear).to receive(:wear_equipment_set?).and_return(false)
      allow(buddy).to receive(:check_prehunt_buffs) { buddy.stop_hunting(:too_injured) }

      run_main(hunt_info)

      expect(events).to include([:message, '***STATUS*** Stopping all hunting because you are too injured to hunt'])
      expect(events).not_to include([:message, '***STATUS*** Stopping all hunting because your combat gear set is not all worn'])
      # Only main's return to the safe room wears the set; the gear check never ran.
      expect(gear).to have_received(:wear_equipment_set?).once
    end

    context 'when the hunt comes from a hunting_file_list file that redefines the set' do
      # Etreu-setup.yaml lists `hunting_file_list: setup, back`; Etreu-back.yaml
      # redefines gear_sets.standard. initialize adds 'back' to that file's
      # hunts' args, and combat-trainer reads get_settings(['back']).
      let(:back_settings) do
        OpenStruct.new(gear_sets: { 'standard' => ['steel sallet', 'morgawr shield'] })
      end
      let(:hunt_settings) { { ['back'] => back_settings } }
      let(:managers) { [] }

      before do
        allow(EquipmentManager).to receive(:new) do |settings|
          managers << settings
          gear
        end
      end

      it 'wears the set the hunt\'s own settings define, with an EquipmentManager built from them' do
        allow(gear).to receive(:wear_equipment_set?) { |set| events << [:wear, set] && true }

        run_main(hunt_info('args' => ['back']))

        expect(buddy).to have_received(:get_settings).with(['back'])
        expect(managers.first).to be(back_settings)
        expect(events).to include([:hunt, ['back']])
      end

      it 'stops when an item only the hunt\'s set lists is missing' do
        own_set_worn = ->(settings) { settings.equal?(buddy.instance_variable_get(:@settings)) }
        allow(gear).to receive(:wear_equipment_set?) { own_set_worn.call(managers.last) }

        run_main(hunt_info('args' => ['back']))

        expect(events).to include([:message, '***STATUS*** Stopping all hunting because your combat gear set is not all worn'])
        expect(events.map(&:first)).not_to include(:find_room, :hunt)
      end

      it 'hunts when only hunting-buddy\'s own set has an item missing' do
        hunt_set_worn = ->(settings) { settings.equal?(back_settings) }
        allow(gear).to receive(:wear_equipment_set?) { hunt_set_worn.call(managers.last) }

        run_main(hunt_info('args' => ['back']))

        expect(events).to include([:hunt, ['back']])
      end

      it 'reads a set defined only in the hunt\'s file when hunting-buddy\'s own settings define none' do
        buddy.instance_variable_get(:@settings).gear_sets = nil
        allow(gear).to receive(:wear_equipment_set?).and_return(false)

        run_main(hunt_info('args' => ['back']))

        expect(gear).to have_received(:wear_equipment_set?).with('standard').at_least(:once)
        expect(events.map(&:first)).not_to include(:hunt)
      end
    end
  end

  describe '#combat_gear_on?' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:gear) { double('EquipmentManager', wear_equipment_set?: true) }

    let(:hunt_args) { ['a', 'd0'] }

    # The settings get_settings returns for the hunt's args; hunting-buddy's
    # own @settings are something else, so an example that read them would fail.
    def settings(**values)
      hunt = OpenStruct.new(values)
      allow(buddy).to receive(:get_settings).with(hunt_args).and_return(hunt)
      buddy.instance_variable_set(:@settings, OpenStruct.new(gear_sets: { 'standard' => ['wrong set'] }, combat_trainer_gear_set: 'wrong'))
      hunt
    end

    def check = buddy.send(:combat_gear_on?, hunt_args)

    before { allow(EquipmentManager).to receive(:new).and_return(gear) }

    it 'is true, wearing nothing, when no gear sets are defined' do
      settings

      expect(check).to be true
      expect(EquipmentManager).not_to have_received(:new)
    end

    it 'is true, wearing nothing, when the set it would wear is not defined' do
      settings(gear_sets: { 'swimming' => ['fins'] })

      expect(check).to be true
      expect(EquipmentManager).not_to have_received(:new)
    end

    it 'is true, wearing nothing, when the set lists nothing' do
      settings(gear_sets: { 'standard' => nil })

      expect(check).to be true
      expect(EquipmentManager).not_to have_received(:new)
    end

    it 'wears combat_trainer_gear_set when it is set, not standard' do
      settings(combat_trainer_gear_set: 'hunting', gear_sets: { 'standard' => ['robe'], 'hunting' => ['hauberk'] })

      check

      expect(gear).to have_received(:wear_equipment_set?).with('hunting')
    end

    it 'reads the set from the settings for the hunt\'s args and builds the EquipmentManager from them' do
      hunt = settings(gear_sets: { 'standard' => ['hauberk'] })

      check

      expect(EquipmentManager).to have_received(:new).with(hunt)
      expect(gear).to have_received(:wear_equipment_set?).with('standard')
    end

    it 'is false when wear_equipment_set? reports an item it could not wear' do
      settings(gear_sets: { 'standard' => ['hauberk'] })
      allow(gear).to receive(:wear_equipment_set?).and_return(false)

      expect(check).to be false
    end

    it 'skips the set, as combat-trainer does, while cycling regalia that is worn' do
      settings(cycle_armors_regalia: ['Plate Armor'], gear_sets: { 'standard' => ['hauberk'] })
      allow(DRCA).to receive(:parse_regalia).and_return(['gauntlets'])

      expect(check).to be true
      expect(EquipmentManager).not_to have_received(:new)
    end

    it 'checks the set when regalia cycling is set but no regalia is worn' do
      settings(cycle_armors_regalia: ['Plate Armor'], gear_sets: { 'standard' => ['hauberk'] })
      allow(DRCA).to receive(:parse_regalia).and_return(nil)
      allow(gear).to receive(:wear_equipment_set?).and_return(false)

      expect(check).to be false
    end
  end

  # ===========================================================================
  # A stop during a hunt's setup
  # ===========================================================================
  #
  # $HUNTING_BUDDY.stop_hunting (a fleet manager's stop, the
  # coordinator, combat-trainer's SafetyProcess) can land while main is still
  # setting a hunt up: in a before script, the prehunt buffs or the room
  # search. main ends all hunting at the next step, rather than finishing
  # the setup (the room search can run 30 rounds, each with a 20-40 s wait)
  # and starting the during scripts for a hunt that returns at once.
  describe '#main with a stop during hunt setup' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }
    let(:running) { [] }
    let(:settings) do
      OpenStruct.new(sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: [], custom_hunting_zones: {},
                     hunting_buddies: [], hunting_nemesis: [], empty_hunting_room_messages: ['Is anyone hunting here?'],
                     hunting_room_min_mana: 0, hunting_room_strict_mana: false, hunting_room_max_searches: 30)
    end

    def hunt_info(overrides = {})
      { :zone => 'rats', :duration => 30, 'args' => ['a'], 'before' => ['prep'], 'after' => ['wrapup x'], 'during' => ['tendme'] }.merge(overrides)
    end

    def run_main(*infos)
      buddy.instance_variable_set(:@hunting_info, infos)
      buddy.main
    end

    def without_messages = events.reject { |event| event.first == :message }

    def count_of(kind) = events.count { |event| event.first == kind }

    # Stand-in for lich-5 DRCT.find_empty_room (common-travel.rb,
    # find_empty_room_search): with prefer_buddies a buddy pass walks every
    # room once and asks the predicate only in a reached room holding a
    # friend (and no nemesis); then each attempt walks to every room and asks
    # the predicate in each room it reached (@unreachable rooms are skipped);
    # a room it accepts is then checked for mana when min_mana is set (with
    # strict_mana a room short of mana never counts); after a pass with no
    # room it walks to the idle room and waits 20-40 s, up to max attempts.
    # Copied from lich-5 upstream/main 722399f (common-travel.rb lines
    # 579-705, last changed in 818ec9a); left out: the non-strict mana relax
    # pass, MAX_UNREACHABLE_SEARCHES and the buddy pass's rejected-room skip.
    # Re-check it against lich-5 when find_empty_room changes there.
    def lich_find_empty_room(rooms, idle_room, predicate, min_mana, _strict_mana, max_attempts, prefer_buddies)
      unreachable = @unreachable || []
      if prefer_buddies
        events << [:buddy_pass]
        rooms.each do |room|
          events << [:walk, room]
          DRCT.walk_to(room)
          next if unreachable.include?(room)
          next unless (DRRoom.pcs & UserVars.friends).any? && (DRRoom.pcs & UserVars.hunting_nemesis).none?

          suitable = predicate.call(1)
          suitable &&= DRCA.perc_mana >= min_mana if min_mana.positive?
          return true if suitable
        end
      end
      (1..max_attempts).each do |attempt|
        events << [:attempt, attempt]
        rooms.each do |room|
          events << [:walk, room]
          DRCT.walk_to(room)
          next if unreachable.include?(room)

          suitable = predicate.call(attempt)
          suitable &&= DRCA.perc_mana >= min_mana if min_mana.positive?
          return true if suitable
        end
        events << [:walk, idle_room] << [:idle_pause]
        @on_idle_pause&.call
      end
      false
    end

    before do
      buddy.instance_variable_set(:@settings, settings)
      buddy.instance_variable_set(:@hunting_zones, { 'rats' => [1, 2] })
      buddy.instance_variable_set(:@escort_zones, { 'ship' => { 'base' => 10, 'area' => 'ship_area', 'enter' => 'board' } })
      buddy.instance_variable_set(:@hunting_buddies_max, 2)
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs) { events << [:buffs] }
      allow(buddy).to receive_messages(need_boxes?: true, encumbered?: false)
      allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args] }
      allow(buddy).to receive(:start_script) { |name, _args| events << [:start, name] && running << name }
      allow(buddy).to receive(:stop_script) { |name| events << [:stop, name] && running.delete(name) }
      allow(buddy).to receive(:run_blocking_script) { |name, args = []| events << [:run, name, args] }
      allow(buddy).to receive(:pause)
      allow(buddy).to receive(:waitrt?)
      allow(buddy).to receive(:fput) { |command| events << [:fput, command] }
      allow(Script).to receive(:running?) { |name| running.include?(name) }
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:retreat) { events << [:retreat] }
      allow(DRC).to receive(:bput).with('stow feet', any_args).and_return('Stow what?')
      # Every room has someone hiding in it, so the search never takes one.
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && 'Roundtime: 3 sec.' }
      allow(buddy).to receive(:reget).and_return(['You search around for a moment.', 'You notice the vague silhouette of Mallory.'])
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCA).to receive(:perc_mana) { events << [:perc_mana] && 5 }
      allow(DRCMM).to receive(:moons_visible?).and_return(true)
      allow(DRCT).to receive(:walk_to)
      allow(DRCT).to receive(:find_empty_room) { |*args| lich_find_empty_room(*args) }
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 999))
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      DRRoom.pcs = []
      DRRoom.group_members = []
    end

    it 'runs no more before scripts, buffs, search, during scripts or hunt after a stop in a before script, and runs its after scripts' do
      allow(buddy).to receive(:run_blocking_script) do |name, args = []|
        events << [:run, name, args]
        buddy.stop_hunting if name == 'prep'
      end

      run_main(hunt_info('before' => ['prep', 'second-prep']), hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
      expect(DRCT).to have_received(:walk_to).with(851)
    end

    # the cause a stop_hunting caller passes reaches main's status line.
    it "says the stop's cause when it ends all hunting after a stop with a cause in a before script" do
      allow(buddy).to receive(:run_blocking_script) do |name, args = []|
        events << [:run, name, args]
        buddy.stop_hunting(:too_injured) if name == 'prep'
      end

      run_main(hunt_info, hunt_info('args' => ['b'], 'after' => ['second-after']))

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because you are too injured to hunt'])
      expect(events.flatten.grep(/manual intervention/)).to be_empty
    end

    it "says the stop's cause as it enters a hunt a stop with a cause called off during the escort" do
      allow(buddy).to receive(:run_blocking_script) do |name, args = []|
        events << [:run, name, args]
        buddy.stop_hunting(:ct_stunned) if args == %w[ship_area board]
      end

      run_main(hunt_info(zone: ['ship']))

      expect(events).to include([:message, '***STATUS*** Stopping because combat-trainer stopped for a stun at low health'])
      expect(events.flatten.grep(/manual intervention/)).to be_empty
    end

    it 'does not search for a room or start the hunt after a stop during the prehunt buffs, and runs its after scripts' do
      allow(buddy).to receive(:check_prehunt_buffs) { events << [:buffs] && buddy.stop_hunting }

      run_main(hunt_info)

      expect(without_messages).to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    it 'ends the room search at the next room after a stop during a SEARCH of an occupied room: no more rounds, no during scripts, no hunt' do
      allow(DRC).to receive(:bput).with('search', any_args) do
        events << [:search]
        buddy.stop_hunting # lands while the first room is being searched
        'Roundtime: 3 sec.'
      end

      run_main(hunt_info)

      expect([count_of(:attempt), count_of(:search), count_of(:idle_pause)]).to eq([1, 1, 0])
      expect(events.select { |event| event.first == :fput }).to be_empty
      expect(without_messages.reject { |event| %i[attempt walk search].include?(event.first) })
        .to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    # An empty room: without the checks after the SEARCH and in the listen
    # loop the room check would say the empty-room line, listen 10 s, take
    # the room and enter the hunt only to stop it.
    it 'calls off the room check of an empty room after a stop during its SEARCH: no say, no listen, no hunt' do
      allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.stop_hunting && 'Roundtime: 3 sec.' }

      run_main(hunt_info)

      expect([count_of(:attempt), count_of(:search), count_of(:fput)]).to eq([1, 1, 0])
      expect(buddy).not_to have_received(:pause)
      expect(without_messages.reject { |event| %i[attempt walk search].include?(event.first) })
        .to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    it 'calls off the room check of an empty room after a stop while it listens: no more listening, no hunt' do
      allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
      pauses = 0
      allow(buddy).to receive(:pause) { buddy.stop_hunting if (pauses += 1) == 3 }

      run_main(hunt_info)

      expect([count_of(:attempt), count_of(:search), count_of(:fput), pauses]).to eq([1, 1, 1, 3])
      expect(events).not_to include([:hunt, ['a']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'], [:run, 'wrapup', ['x']])
    end

    # The loop-top check: a stop already pending when a hunt comes up ends
    # all hunting there, before the enough-boxes skip (which runs no scripts).
    it 'stops all hunting, running the after scripts, when a stop is pending at a boxes hunt you have enough boxes for' do
      allow(buddy).to receive(:need_boxes?).and_return(false)
      buddy.stop_hunting

      run_main(hunt_info('boxes' => true))

      expect(without_messages).to eq([[:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
      expect(events).not_to include([:message, '***STATUS*** Skipping hunt because have enough boxes'])
    end

    # a stop pending with a bleed stop winds down as the bleed stop
    # (retreat, then tendme stop), whatever the stop's cause: you are
    # bleeding either way.
    it 'winds a stop pending with a bleeding stop at the top of a hunt down as the bleed stop: retreat, tendme stop, after scripts' do
      buddy.stop_hunting
      buddy.stopped_for_bleeding = true
      running << 'tendme'

      run_main(hunt_info)

      expect(events).to include([:message, '***STATUS*** Stopping all hunting because bleeding'])
      expect(events).not_to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
      expect(without_messages).to eq([[:retreat], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
    end

    it 'ends the room search at the first room of the next round after a stop during the wait between rounds' do
      @on_idle_pause = -> { buddy.stop_hunting }

      run_main(hunt_info)

      expect([count_of(:attempt), count_of(:search)]).to eq([2, 2])
      expect(events).not_to include([:hunt, ['a']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    # Answering "this room will do" would not end lich-5's search: it still
    # percs the room's mana, and with hunting_room_strict_mana a room short of
    # mana keeps the search going.
    it 'ends the room search without checking mana, with hunting_room_strict_mana and a mana minimum' do
      settings.hunting_room_min_mana = 30
      settings.hunting_room_strict_mana = true
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.stop_hunting && 'Roundtime: 3 sec.' }

      run_main(hunt_info)

      expect([count_of(:attempt), count_of(:search), count_of(:perc_mana)]).to eq([1, 1, 0])
      expect(events).not_to include([:hunt, ['a']])
    end

    # With prefer_buddies, lich-5's buddy pass asks the room check only in a
    # room holding a friend, so a stop during it takes effect at the first
    # room of the empty-room pass that follows (the buddy pass is not cut
    # short without a lich-5 change).
    it 'with prefer_buddies, ends the room search at the first room of the empty-room pass, before any SEARCH' do
      allow(DRCT).to receive(:walk_to) { |room| buddy.stop_hunting if room == 1 }

      run_main(hunt_info('prefer_buddies' => true))

      expect(events.select { |event| %i[buddy_pass attempt walk].include?(event.first) })
        .to eq([[:buddy_pass], [:walk, 1], [:walk, 2], [:attempt, 1], [:walk, 1]])
      expect([count_of(:search), count_of(:idle_pause)]).to eq([0, 0])
      expect(events).not_to include([:hunt, ['a']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'], [:run, 'wrapup', ['x']])
    end

    # lich-5's buddy pass reads UserVars.hunting_nemesis itself, so it only
    # skips a room a buddy shares with the nemesis when hunting-buddy stored
    # the yaml's names in the game's form; a plain name stored as-is made
    # its Array & String raise TypeError. Each pass's room check is recorded
    # as :room_check.
    [['carl'], 'carl', 'Carl'].each do |nemesis|
      it "with prefer_buddies, the buddy pass skips a room Bob shares with Carl (hunting_nemesis: #{nemesis.inspect})" do
        settings.hunting_buddies = ['Bob']
        settings.hunting_nemesis = nemesis
        settings.hunting_room_max_searches = 1
        DRRoom.pcs = %w[Bob Carl]
        allow(DRCT).to receive(:find_empty_room) do |rooms, idle_room, predicate, *rest|
          checked = lambda do |attempt|
            events << [:room_check]
            predicate.call(attempt)
          end
          lich_find_empty_room(rooms, idle_room, checked, *rest)
        end

        expect(buddy.find_hunting_room?(['rats'], 851, true, false)).to be false

        expect(events.select { |event| %i[buddy_pass attempt walk room_check].include?(event.first) })
          .to eq([[:buddy_pass], [:walk, 1], [:walk, 2],
                  [:attempt, 1], [:walk, 1], [:room_check], [:walk, 2], [:room_check], [:walk, 851]])
      end
    end

    it 'skips a room the walk could not reach and ends the room search at the next room it reached' do
      @unreachable = [1]
      allow(DRCT).to receive(:walk_to) { |room| buddy.stop_hunting if room == 1 }

      run_main(hunt_info)

      expect(events.select { |event| event.first == :walk }).to eq([[:walk, 1], [:walk, 2]])
      expect(count_of(:search)).to eq(0)
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    it 'does not take the fallback escort zone after a stop during the search, and runs the after scripts' do
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.stop_hunting && 'Roundtime: 3 sec.' }

      run_main(hunt_info(zone: %w[rats ship]))

      expect(events.select { |event| event[0..1] == [:run, 'bescort'] }).to be_empty
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'], [:run, 'wrapup', ['x']])
    end

    # Once a room is found (here: an escort zone entered) the hunt still runs
    # its plugins' before_hunt/after_hunt (a find_room plugin's room claim is
    # released in after_hunt) and the escort out, as for a stop during the
    # hunt; only the during scripts are no longer started just to be stopped.
    it 'starts no during scripts but still enters and leaves the hunt after a stop while taking the escort in' do
      allow(buddy).to receive(:run_blocking_script) do |name, args = []|
        events << [:run, name, args]
        buddy.stop_hunting if args == %w[ship_area board]
      end

      run_main(hunt_info(zone: ['ship']))

      expect(without_messages).to eq([
                                       [:run, 'prep', []], [:buffs], [:run, 'bescort', %w[ship_area board]],
                                       [:hunt, ['a']], [:run, 'bescort', %w[ship_area exit]], [:run, 'wrapup', ['x']]
                                     ])
      expect(events).to include([:message, '***STATUS*** Stopping because manual intervention'])
      expect(events).not_to include([:message, '***STATUS*** STOP tendme'])
    end

    it 'does not take a leading escort zone after a stop during the walk to its base, and runs the after scripts' do
      allow(DRCT).to receive(:walk_to) { |room| buddy.stop_hunting if room == 10 }

      run_main(hunt_info(zone: ['ship']))

      expect(without_messages).to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
      expect(buddy.instance_variable_get(:@exit)).to be_nil
    end

    it 'does not take the fallback escort zone after a stop during the walk to its base, and runs the after scripts' do
      settings.hunting_room_max_searches = 1
      allow(DRCT).to receive(:walk_to) { |room| buddy.stop_hunting if room == 10 }

      run_main(hunt_info(zone: %w[rats ship]))

      expect(events.select { |event| event[0..1] == [:run, 'bescort'] }).to be_empty
      expect(events).not_to include([:hunt, ['a']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'], [:run, 'wrapup', ['x']])
      expect(buddy.instance_variable_get(:@exit)).to be_nil
    end

    it 'does not run the prehunt buff after a stop during the walk to the buffing room' do
      settings.waggle_sets = { 'prehunt' => { 'Bless' => {} } }
      buddy.instance_variable_set(:@prehunt_buff_waggle, 'prehunt')
      buddy.instance_variable_set(:@prehunt_buffing_room, 77)
      allow(buddy).to receive(:check_prehunt_buffs).and_call_original
      allow(DRCT).to receive(:walk_to) { |room| buddy.stop_hunting if room == 77 }

      run_main(hunt_info)

      expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    it 'does not restock after a stop during the bundling rope trip' do
      settings.sell_loot_skip_bank = false
      allow(buddy).to receive(:check_bundling_rope) { buddy.stop_hunting }

      run_main(hunt_info)

      expect(without_messages).to eq([[:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
    end

    # Not bleeding: the too-injured stop takes the room the search was in
    # (lich-5 returns it as found), so the hunt is entered and left as for a
    # stop after a room is found, saying why.
    it 'enters and leaves the hunt without its during scripts when the search found you too injured, not bleeding' do
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && "You're not in any condition to be searching around." }
      allow(buddy).to receive(:bleeding?).and_return(false)

      run_main(hunt_info)

      expect(without_messages.reject { |event| %i[attempt walk search].include?(event.first) })
        .to eq([[:run, 'prep', []], [:buffs], [:hunt, ['a']], [:run, 'wrapup', ['x']]])
      expect(count_of(:search)).to eq(1)
      expect(events).to include([:message, '***STATUS*** Stopping because you are too injured to hunt'])
      expect(events).not_to include([:message, '***STATUS*** STOP tendme'])
    end

    # With a mana minimum (not a Moon Mage or Trader) lich-5 PERCs the
    # too-injured room, finds it short and moves on; the room check then ends
    # the search at the next room, so all hunting stops.
    it 'stops all hunting when the too-injured room is short of mana, without searching another room' do
      settings.hunting_room_min_mana = 30
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && "You're not in any condition to be searching around." }
      allow(buddy).to receive(:bleeding?).and_return(false)

      run_main(hunt_info)

      expect([count_of(:search), count_of(:perc_mana), count_of(:attempt)]).to eq([1, 1, 1])
      expect(events).not_to include([:hunt, ['a']])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because you are too injured to hunt'], [:run, 'wrapup', ['x']])
    end

    it 'still retreats and stops tendme, not the during scripts, when the search found you too injured and bleeding' do
      allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && "You're not in any condition to be searching around." }
      allow(buddy).to receive(:bleeding?).and_return(true)
      running << 'tendme'

      run_main(hunt_info('during' => ['perf']))

      expect(without_messages.reject { |event| %i[attempt walk search].include?(event.first) })
        .to eq([[:run, 'prep', []], [:buffs], [:retreat], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
      expect(events).to include([:message, '***STATUS*** Stopping all hunting because bleeding'])
    end

    it 'searches and hunts as before when no stop comes' do
      allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])

      run_main(hunt_info)

      expect(without_messages.reject { |event| %i[attempt walk search fput].include?(event.first) })
        .to eq([[:run, 'prep', []], [:buffs], [:start, 'tendme'], [:hunt, ['a']], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
    end

    # $HUNTING_BUDDY.next_hunt ("end the current hunt and move on to
    # the next") called while main sets a hunt up used to be ignored until
    # the hunt loop: the before scripts, buffs, room search and the
    # combat-trainer start all ran, then the hunt stopped on tick 0. Setup
    # now honours it at the same steps as a stop, but skips only this hunt:
    # its after scripts run, then the next hunt is set up as usual. One left
    # over from outside a hunt (between hunts, or while the run was being
    # built) is cleared at the top of each hunt.
    context 'when next_hunt is called instead of stop_hunting' do
      before do
        # Later hunts start in the zone you are in: no second room search.
        allow(buddy).to receive(:in_hunting_zone?).and_return(true)
        # The next_hunt still pending as #hunt is called (nil before any was).
        allow(buddy).to receive(:hunt) { |plan| events << [:hunt, plan.args, buddy.instance_variable_get(:@next_hunt) || false] }
      end

      def search_noise = %i[attempt walk search fput]

      it 'skips only this hunt after a next_hunt in a before script: no more of its before scripts, buffs, search, during scripts or hunt' do
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          buddy.next_hunt if name == 'prep'
        end

        run_main(hunt_info('before' => %w[prep second-prep]), hunt_info('args' => ['b'], 'before' => ['prep-b'], 'after' => ['second-after']))

        expect(without_messages).to eq([
                                         [:run, 'prep', []], [:run, 'wrapup', ['x']],
                                         [:run, 'prep-b', []], [:buffs], [:start, 'tendme'], [:hunt, ['b'], false], [:stop, 'tendme'],
                                         [:run, 'second-after', []]
                                       ])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
        expect(events.grep(->(event) { event.last.to_s.include?('Stopping all hunting') })).to be_empty
        # Used up by the skip: hunt 2 has no leftover to drop.
        expect(events).not_to include([:message, '***STATUS*** Ignoring next_hunt called between hunts'])
      end

      # As the hunt's start would have: no hunt of this run stops it
      # otherwise, and the after scripts and the walk to the safe room would
      # run beside it.
      it 'stops a combat-trainer already running before the after scripts of a hunt a next_hunt skipped' do
        $COMBAT_TRAINER = nil
        running << 'combat-trainer'
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          buddy.next_hunt if name == 'prep'
        end

        run_main(hunt_info)

        expect(without_messages).to eq([[:run, 'prep', []], [:stop, 'combat-trainer'], [:run, 'wrapup', ['x']]])
        expect(events.filter_map { |kind, text| text if kind == :message && text.match?(/Skipping hunt|already running/) })
          .to eq(['***STATUS*** Skipping hunt because next_hunt was called',
                  '***STATUS*** combat-trainer is already running; stopping it as this hunt is skipped'])
      end

      # main clears the leftover before it says so: one that comes in while
      # the line prints was called during this hunt's setup and skips it.
      it 'keeps a next_hunt that comes in while it reports dropping a leftover one, and skips the hunt for it' do
        buddy.next_hunt
        allow(DRC).to receive(:message) do |message|
          events << [:message, message]
          buddy.next_hunt if message == '***STATUS*** Ignoring next_hunt called between hunts'
        end

        run_main(hunt_info)

        expect(without_messages).to eq([[:run, 'wrapup', ['x']]])
        expect(events.filter_map { |kind, text| text if kind == :message && text.match?(/next_hunt/) })
          .to eq(['***STATUS*** Ignoring next_hunt called between hunts',
                  '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      it 'does not search for a room or start the hunt after a next_hunt during the prehunt buffs, and runs its after scripts' do
        allow(buddy).to receive(:check_prehunt_buffs) { events << [:buffs] && buddy.next_hunt }

        run_main(hunt_info)

        expect(without_messages).to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
        expect(buddy.instance_variable_get(:@next_hunt)).to be(false)
      end

      it 'does not run the prehunt buff after a next_hunt during the walk to the buffing room' do
        settings.waggle_sets = { 'prehunt' => { 'Bless' => {} } }
        buddy.instance_variable_set(:@prehunt_buff_waggle, 'prehunt')
        buddy.instance_variable_set(:@prehunt_buffing_room, 77)
        allow(buddy).to receive(:check_prehunt_buffs).and_call_original
        allow(DRCT).to receive(:walk_to) { |room| buddy.next_hunt if room == 77 }

        run_main(hunt_info)

        expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      it 'ends the room search at the next room after a next_hunt during a SEARCH: no more rounds, no during scripts, no hunt' do
        allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.next_hunt && 'Roundtime: 3 sec.' }

        run_main(hunt_info)

        expect([count_of(:attempt), count_of(:search), count_of(:idle_pause), count_of(:fput)]).to eq([1, 1, 0, 0])
        expect(without_messages.reject { |event| search_noise.include?(event.first) })
          .to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      # An empty room: without the check after the SEARCH the room check
      # would say the empty-room line, listen 10 s and take the room.
      it 'calls off the room check of an empty room after a next_hunt during its SEARCH: no say, no listen, no hunt' do
        allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
        allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.next_hunt && 'Roundtime: 3 sec.' }

        run_main(hunt_info)

        expect([count_of(:attempt), count_of(:search), count_of(:fput)]).to eq([1, 1, 0])
        expect(buddy).not_to have_received(:pause)
        expect(without_messages.reject { |event| search_noise.include?(event.first) })
          .to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      it 'ends the room search at the first room of the next round after a next_hunt during the wait between rounds' do
        @on_idle_pause = -> { buddy.next_hunt }

        run_main(hunt_info)

        expect([count_of(:attempt), count_of(:search)]).to eq([2, 2])
        expect(events.any? { |event| event.first == :hunt }).to be false
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'], [:run, 'wrapup', ['x']])
      end

      it 'calls off the room check of an empty room after a next_hunt while it listens: no more listening, no hunt' do
        allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
        pauses = 0
        allow(buddy).to receive(:pause) { buddy.next_hunt if (pauses += 1) == 3 }

        run_main(hunt_info)

        expect([count_of(:search), pauses]).to eq([1, 3])
        expect(events.any? { |event| event.first == :hunt }).to be false
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'], [:run, 'wrapup', ['x']])
      end

      it 'does not walk to or take the fallback escort zone after a next_hunt during the search' do
        allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.next_hunt && 'Roundtime: 3 sec.' }

        run_main(hunt_info(zone: %w[rats ship]))

        expect(DRCT).not_to have_received(:walk_to).with(10)
        expect(events.select { |event| event[0..1] == [:run, 'bescort'] }).to be_empty
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'], [:run, 'wrapup', ['x']])
      end

      it 'does not take a leading escort zone after a next_hunt during the walk to its base' do
        allow(DRCT).to receive(:walk_to) { |room| buddy.next_hunt if room == 10 }

        run_main(hunt_info(zone: ['ship']))

        expect(without_messages).to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
        expect(buddy.instance_variable_get(:@exit)).to be_nil
      end

      # Once a room is found the call-off is #hunt's (it keeps the plugins'
      # before_hunt/after_hunt paired and says why); main only leaves the
      # during scripts unstarted and still takes the escort out.
      it 'starts no during scripts but hands the hunt its pending next_hunt after one while taking the escort in' do
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          buddy.next_hunt if args == %w[ship_area board]
        end

        run_main(hunt_info(zone: ['ship']))

        expect(without_messages).to eq([
                                         [:run, 'prep', []], [:buffs], [:run, 'bescort', %w[ship_area board]],
                                         [:hunt, ['a'], true], [:run, 'bescort', %w[ship_area exit]], [:run, 'wrapup', ['x']]
                                       ])
        expect(events.grep(->(event) { event.last.to_s.start_with?('***STATUS*** Stopping') })).to be_empty
      end

      it 'clears a next_hunt called during the previous hunt\'s after scripts: the next hunt is set up and hunted in full' do
        allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          buddy.next_hunt if name == 'wrapup'
        end

        run_main(hunt_info, hunt_info('args' => ['b'], 'before' => ['prep-b'], 'after' => ['second-after']))

        steps = without_messages.reject { |event| search_noise.include?(event.first) }
        expect(steps).to eq([
                              [:run, 'prep', []], [:buffs], [:start, 'tendme'], [:hunt, ['a'], false],
                              [:stop, 'tendme'], [:run, 'wrapup', ['x']],
                              [:run, 'prep-b', []], [:buffs], [:start, 'tendme'], [:hunt, ['b'], false],
                              [:stop, 'tendme'], [:run, 'second-after', []]
                            ])
        expect(events).not_to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
        # Dropped, but not silently: said once, between wrapup and hunt 2's before scripts.
        expect(events.count([:message, '***STATUS*** Ignoring next_hunt called between hunts'])).to eq(1)
        expect(events.index([:message, '***STATUS*** Ignoring next_hunt called between hunts'])).to be_between(events.index([:run, 'wrapup', ['x']]), events.index([:run, 'prep-b', []]))
      end

      it 'clears a next_hunt called while the run was being built (here: during the restock): the first hunt goes ahead' do
        settings.sell_loot_skip_bank = false
        allow(buddy).to receive(:reget).and_return(['You search around for a moment.'])
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          buddy.next_hunt if name == 'restock'
        end

        run_main(hunt_info)

        expect(without_messages.reject { |event| search_noise.include?(event.first) })
          .to eq([[:run, 'restock', []], [:run, 'prep', []], [:buffs], [:start, 'tendme'], [:hunt, ['a'], false], [:stop, 'tendme'], [:run, 'wrapup', ['x']]])
        expect(events.count([:message, '***STATUS*** Ignoring next_hunt called between hunts'])).to eq(1)
        expect(events.index([:message, '***STATUS*** Ignoring next_hunt called between hunts'])).to be < events.index([:run, 'prep', []])
      end

      it 'ends all hunting when a stop and a next_hunt both come in during a before script' do
        allow(buddy).to receive(:run_blocking_script) do |name, args = []|
          events << [:run, name, args]
          (buddy.next_hunt && buddy.stop_hunting) if name == 'prep'
        end

        run_main(hunt_info, hunt_info('args' => ['b'], 'before' => ['prep-b'], 'after' => ['second-after']))

        expect(without_messages).to eq([[:run, 'prep', []], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
        expect(events).not_to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      # The stop is checked first at every setup step, not only after the
      # before scripts: skipping first would run this hunt's after scripts,
      # then end all hunting at the next hunt and run its after scripts too.
      it 'ends all hunting when a stop and a next_hunt both come in during the prehunt buffs' do
        allow(buddy).to receive(:check_prehunt_buffs) { events << [:buffs] && buddy.next_hunt && buddy.stop_hunting }

        run_main(hunt_info, hunt_info('args' => ['b'], 'before' => ['prep-b'], 'after' => ['second-after']))

        expect(without_messages).to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
        expect(events).not_to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end

      it 'ends all hunting when a stop and a next_hunt both come in during the room search' do
        allow(DRC).to receive(:bput).with('search', any_args) { events << [:search] && buddy.next_hunt && buddy.stop_hunting && 'Roundtime: 3 sec.' }

        run_main(hunt_info, hunt_info('args' => ['b'], 'before' => ['prep-b'], 'after' => ['second-after']))

        expect(without_messages.reject { |event| search_noise.include?(event.first) })
          .to eq([[:run, 'prep', []], [:buffs], [:run, 'wrapup', ['x']]])
        expect(events).to include([:message, '***STATUS*** Stopping all hunting because manual intervention'])
        expect(events).not_to include([:message, '***STATUS*** Skipping hunt because next_hunt was called'])
      end
    end
  end

  # ===========================================================================
  # next_hunt between hunts, through main and the real #hunt
  # ===========================================================================
  #
  # Ported from the audit's caller-stop proof (example B): a next_hunt called
  # while hunt 1's after scripts ran (the user, or a plugin, asking to move on
  # while the hunt winds down) carried into hunt 2: its before scripts, room
  # search and combat-trainer start-up all ran, then hunt 2 ended on its first
  # tick as manual intervention. main now clears it at the top of hunt 2.
  describe '#main with next_hunt outside the hunt loop' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:events) { [] }
    let(:combat_trainer_class) do
      Class.new do
        def running = !@stopped
        def stop = (@stopped = true)
      end
    end

    before do
      buddy.instance_variable_set(:@settings, OpenStruct.new(sell_loot_skip_bank: true, safe_room: 851, cyclic_no_release: [],
                                                             health_threshold: 0, stop_hunting_if_bleeding: false))
      buddy.instance_variable_set(:@stop_on_familiar_drag, false)
      allow(DRStats).to receive(:health).and_return(100)
      allow(Room).to receive(:current).and_return(OpenStruct.new(id: 100))
      allow(DRC).to receive(:message) { |message| events << [:message, message] }
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:retreat)
      allow(DRC).to receive(:bput).with('stow feet', any_args).and_return('Stow what?')
      allow(DRC).to receive_messages(right_hand: nil, left_hand: nil)
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCT).to receive(:walk_to)
      allow(EquipmentManager).to receive(:new).and_return(double(wear_equipment_set?: true))
      allow(Script).to receive(:running?).and_return(false)
      allow(Script).to receive(:running?).with('combat-trainer') { $COMBAT_TRAINER&.running || false }
      allow(buddy).to receive(:start_script) do |name, args|
        events << [:start, name, args]
        $COMBAT_TRAINER = combat_trainer_class.new
      end
      allow(buddy).to receive(:fput)
      allow(buddy).to receive_messages(encumbered?: false, need_boxes?: true, in_hunting_zone?: true)
      allow(buddy).to receive(:check_bundling_rope)
      allow(buddy).to receive(:check_prehunt_buffs)
      allow(buddy).to receive(:find_hunting_room?) { events << [:find_room] && true }
      bound_hunt_loop(buddy)
      ticks = events
      plugin = Object.new
      plugin.define_singleton_method(:hunt_tick) do |_buddy, counter:|
        ticks << [:tick, counter]
        :break if counter == 2
      end
      HuntingBuddy.register_plugin(plugin)
    end

    after do
      HuntingBuddy.instance_variable_set(:@registered_plugins, [])
      $COMBAT_TRAINER = nil
    end

    it 'hunts the next hunt in full after a next_hunt during the previous hunt\'s after scripts' do
      allow(buddy).to receive(:run_blocking_script) do |name, _args = []|
        events << [:run, name]
        buddy.next_hunt if name == 'wrapup1' # `;e $HUNTING_BUDDY.next_hunt` while hunt 1 winds down
      end
      buddy.instance_variable_set(:@hunting_info, [
                                    { :zone => 'rats', :duration => 30, 'args' => ['one'], 'before' => ['prep1'], 'after' => ['wrapup1'] },
                                    { :zone => 'rats', :duration => 30, 'args' => ['two'], 'before' => ['prep2'], 'after' => ['wrapup2'] }
                                  ])

      buddy.main

      hunt_two = events.drop_while { |event| event != [:run, 'wrapup1'] }.drop(1)
      expect(hunt_two.reject { |event| event.first == :message }).to eq([
                                                                          [:run, 'prep2'], [:start, 'combat-trainer', ['two']],
                                                                          [:tick, 0], [:tick, 1], [:tick, 2], [:run, 'wrapup2']
                                                                        ])
      expect(hunt_two.map(&:last).grep(/manual intervention|Skipping hunt/)).to be_empty
      expect(hunt_two.first).to eq([:message, '***STATUS*** Ignoring next_hunt called between hunts'])
      expect(buddy.hunt_stop_reason).to be_nil
    end
  end

  # ===========================================================================
  # Smaller helpers
  # ===========================================================================

  describe '#encumbered?' do
    let(:buddy) { HuntingBuddy.allocate }

    it 'is false without a threshold, without checking encumbrance' do
      allow(DRC).to receive(:check_encumbrance)

      expect(buddy.encumbered?(nil)).to be false
      expect(DRC).not_to have_received(:check_encumbrance)
    end

    it 'is true at the threshold and false below it' do
      allow(DRC).to receive(:check_encumbrance).and_return(3)

      expect(buddy.encumbered?(3)).to be true
      expect(buddy.encumbered?(4)).to be false
    end

    it 'caps the threshold at 11' do
      allow(DRC).to receive(:check_encumbrance).and_return(11)

      expect(buddy.encumbered?(99)).to be true
    end
  end

  describe '#need_boxes?' do
    let(:buddy) { HuntingBuddy.allocate }

    it 'is true while the box count is at or below box_hunt_minimum' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(box_hunt_minimum: 2))
      allow(DRCI).to receive(:count_all_boxes).and_return(2)

      expect(buddy.need_boxes?).to be true
    end

    it 'is false once the box count is above box_hunt_minimum' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(box_hunt_minimum: 2))
      allow(DRCI).to receive(:count_all_boxes).and_return(3)

      expect(buddy.need_boxes?).to be false
    end

    it 'is false when box_hunt_minimum is blank' do
      buddy.instance_variable_set(:@settings, OpenStruct.new(box_hunt_minimum: nil))

      expect(buddy.need_boxes?).to be false
    end
  end

  # combat-trainer publishes $COMBAT_TRAINER as its #initialize starts,
  # seconds before its processes exist, and the handle is nil before that. A
  # hunt that goes on without a ready combat-trainer (30 s start wait) asks
  # over_box_limit? in that window.
  describe '#over_box_limit?' do
    include GameLineFeed

    let(:buddy) { HuntingBuddy.allocate }

    after(:each) { $COMBAT_TRAINER = nil }

    it 'is falsy, not an error, while $COMBAT_TRAINER is still nil' do
      $COMBAT_TRAINER = nil

      expect(buddy.over_box_limit?).to be_nil
    end

    it 'is falsy, not an error, while combat-trainer is being built and has no loot process yet' do
      $COMBAT_TRAINER = double('CombatTrainer being built')
      allow($COMBAT_TRAINER).to receive(:get_process).with('loot').and_return(nil)

      expect(buddy.over_box_limit?).to be_nil
    end

    it "is the loot process's answer once combat-trainer is built: true at box_loot_limit" do
      $COMBAT_TRAINER = double('CombatTrainer')
      allow($COMBAT_TRAINER).to receive(:get_process).with('loot').and_return(double('LootProcess', at_box_limit?: true))

      expect(buddy.over_box_limit?).to be(true)
    end

    # The real LootProcess, so the box count is the one combat-trainer keeps.
    # The game answers a ground box's "stow <box>" with "You put your <box> in
    # your <container>.", and that stow has to bring the count to the limit.
    it "turns true once combat-trainer's loot process puts away the box that makes 30 of 30 (\"You put your coffer in your traveler's pack.\")" do
      loot = LootProcess.allocate
      { loot_specials: [], gem_nouns: [], box_nouns: %w[coffer strongbox], box_loot_limit: 30, current_box_count: 29 }
        .each { |name, value| loot.instance_variable_set(:"@#{name}", value) }
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(loot).to receive(:pause)
      allow(DRC).to receive(:bput).with('stow coffer', any_args) do |_command, *patterns|
        game_reply(["You put your coffer in your traveler's pack."], patterns)
      end
      $COMBAT_TRAINER = double('CombatTrainer')
      allow($COMBAT_TRAINER).to receive(:get_process).with('loot').and_return(loot)

      expect(buddy.over_box_limit?).to be(false)
      loot.stow_loot('coffer', double('GameState'))
      expect(buddy.over_box_limit?).to be(true)
    end
  end

  describe '#yiamura_all_done?' do
    let(:buddy) { HuntingBuddy.allocate }

    before { allow(Map).to receive(:current).and_return(OpenStruct.new(id: 100)) }

    it 'is true when the yiamura was never raised' do
      UserVars.yiamura = nil

      expect(buddy.yiamura_all_done?).to be true
    end

    it 'is true when it was raised in another room' do
      UserVars.yiamura = { 'last_raised_room_id' => 5, 'last_raised' => Time.now }

      expect(buddy.yiamura_all_done?).to be true
    end

    it 'is false within ten minutes of raising it in this room' do
      UserVars.yiamura = { 'last_raised_room_id' => 100, 'last_raised' => Time.now - 60 }

      expect(buddy.yiamura_all_done?).to be false
    end

    it 'is true more than ten minutes after raising it in this room' do
      UserVars.yiamura = { 'last_raised_room_id' => 100, 'last_raised' => Time.now - 601 }

      expect(buddy.yiamura_all_done?).to be true
    end
  end

  # ===========================================================================
  # Blocking scripts (restock, before/after actions, prehunt buffs, bescort)
  # are hunting-buddy's children, so Lich stops them when it dies
  # ===========================================================================
  #
  # Lich registers a script started with Script.start_child as the starting
  # script's child and, when that script dies, stops its children before its
  # before_dying runs (lich-5 v5.25.1 script.rb Script.start_child,
  # __stop_children; covered by lich-5's script_lifecycle_spec). A script
  # started any other way (DRC.wait_for_script_to_complete starts it with
  # start_script and hands the handle back only after it ended) survives the
  # kill: a bescort or restock could walk into the hunting zone with no
  # combat-trainer. From Lich 5.26.0 Script#pause also pauses the children a
  # script started with Script.start_child, and #unpause restores them, so a
  # blocking script is paused while hunting-buddy is (covered by lich-5's
  # specs); a script started any other way runs on.
  describe 'blocking scripts' do
    let(:buddy) { HuntingBuddy.allocate }
    let(:started) { [] }
    let(:pauses) { [] }

    # A started script that finishes after `checks` running? checks.
    def child_script(checks = 0)
      remaining = checks
      double('Script', running?: false).tap do |script|
        allow(script).to receive(:running?) { (remaining -= 1) >= 0 }
      end
    end

    before do
      allow(DRC).to receive(:message)
      allow(DRC).to receive(:verify_script).and_return(true)
      allow(DRC).to receive(:wait_for_script_to_complete)
      allow(DRCT).to receive(:walk_to)
      allow(buddy).to receive(:pause) { |seconds = 1| pauses << seconds }
      allow(Script).to receive(:start_child) { |name, args| started << [name, args] && child_script }
    end

    describe '#run_blocking_script' do
      it 'starts the script as a child of hunting-buddy, quoting an argument that has a space' do
        buddy.run_blocking_script('buff', ['prehunt', 'two words'])

        expect(started).to eq([['buff', 'prehunt "two words"']])
        expect(DRC).not_to have_received(:wait_for_script_to_complete)
      end

      it 'starts the script with Script.start_child alone, the start Lich pauses along with hunting-buddy' do
        allow(Script).to receive(:start)
        allow(Script).to receive(:run)
        started_before = $started_scripts.dup

        buddy.run_blocking_script('bescort', %w[ship_area exit])

        expect(started).to eq([['bescort', 'ship_area exit']])
        expect(Script).not_to have_received(:start)
        expect(Script).not_to have_received(:run)
        expect(DRC).not_to have_received(:wait_for_script_to_complete)
        expect($started_scripts).to eq(started_before)
      end

      it 'starts a script with no arguments with an empty argument string' do
        buddy.run_blocking_script('restock')

        expect(started).to eq([['restock', '']])
      end

      it 'waits two seconds, then half a second at a time until the script has ended, and returns it' do
        script = child_script(3)
        allow(Script).to receive(:start_child).and_return(script)

        expect(buddy.run_blocking_script('sell-loot')).to be(script)
        expect(pauses).to eq([2, 0.5, 0.5, 0.5])
      end

      it 'waits on that script itself, not on the visible script list (a hidden parent hides its children)' do
        script = child_script(1)
        allow(Script).to receive(:start_child).and_return(script)
        allow(Script).to receive(:running).and_return([])

        buddy.run_blocking_script('sell-loot')

        expect(pauses).to eq([2, 0.5])
      end

      it 'returns nil without waiting when Lich does not start the script' do
        allow(Script).to receive(:start_child).and_return(nil)

        expect(buddy.run_blocking_script('no-such-script')).to be_nil
        expect(pauses).to be_empty
      end

      it 'still tries to start a script verify_script cannot find, as DRC.wait_for_script_to_complete does' do
        allow(DRC).to receive(:verify_script).and_return(false)

        buddy.run_blocking_script('custom-thing', ['x'])

        expect(DRC).to have_received(:verify_script).with('custom-thing')
        expect(started).to eq([%w[custom-thing x]])
      end
    end

    describe '#execute_actions' do
      it 'runs each action, in order, as a child script with its arguments' do
        buddy.execute_actions(['sell-loot', 'buff prehunt now'])

        expect(started).to eq([['sell-loot', ''], ['buff', 'prehunt now']])
      end

      it 'waits for each action to end before starting the next' do
        allow(Script).to receive(:start_child) { |name, _args| started << [name, pauses.size] && child_script(2) }

        buddy.execute_actions(%w[first second])

        expect(started).to eq([['first', 0], ['second', 3]])
      end
    end

    describe '#check_prehunt_buffs' do
      before do
        buddy.instance_variable_set(:@prehunt_buff_waggle, 'prehunt_buffs')
        buddy.instance_variable_set(:@prehunt_buffing_room, 1234)
      end

      it 'walks to the buffing room and runs buff with the waggle set as a child script when the set exists' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(waggle_sets: { 'prehunt_buffs' => {} }))

        buddy.check_prehunt_buffs

        expect(DRCT).to have_received(:walk_to).with(1234)
        expect(started).to eq([%w[buff prehunt_buffs]])
      end

      it 'does nothing when the waggle set is missing' do
        buddy.instance_variable_set(:@settings, OpenStruct.new(waggle_sets: {}))

        buddy.check_prehunt_buffs

        expect(DRCT).not_to have_received(:walk_to)
        expect(started).to be_empty
      end
    end

    describe '#enter_escort_zone' do
      it 'walks to the escort base and takes bescort in as a child script' do
        expect(buddy.enter_escort_zone({ 'base' => 9, 'area' => 'ship_area', 'enter' => 'board' })).to be(true)

        expect(DRCT).to have_received(:walk_to).with(9)
        expect(started).to eq([['bescort', 'ship_area board']])
        expect(buddy.instance_variable_get(:@exit)).to eq(%w[ship_area exit])
      end

      it 'takes no escort and leaves @exit unset after a stop during the walk to the base' do
        allow(DRCT).to receive(:walk_to) { buddy.stop_hunting }

        expect(buddy.enter_escort_zone({ 'base' => 9, 'area' => 'ship_area', 'enter' => 'board' })).to be(false)

        expect(started).to be_empty
        expect(buddy.instance_variable_get(:@exit)).to be_nil
      end
    end
  end

  describe HuntingBuddy::HuntPlan do
    let(:settings) { OpenStruct.new(safe_room: 851, hunting_disable_room_descriptions: true) }

    it 'reads the boxes and moons aliases as well as the long names' do
      expect(described_class.from_info({ 'boxes' => true, 'moons' => true }, settings))
        .to have_attributes(stop_on_boxes: true, stop_on_no_moons: true)
      expect(described_class.from_info({ 'stop_on_boxes' => true, 'stop_on_moons' => true }, settings))
        .to have_attributes(stop_on_boxes: true, stop_on_no_moons: true)
    end

    it 'turns a single zone into a list and drops a missing one' do
      expect(described_class.from_info({ zone: 'rats' }, settings).hunting_zones).to eq(['rats'])
      expect(described_class.from_info({ zone: %w[rats goblins] }, settings).hunting_zones).to eq(%w[rats goblins])
      expect(described_class.from_info({}, settings).hunting_zones).to eq([])
    end

    it 'waits in safe_room unless full_waiting_room is given' do
      expect(described_class.from_info({}, settings).waiting_room).to eq(851)
      expect(described_class.from_info({ 'full_waiting_room' => 42 }, settings).waiting_room).to eq(42)
    end

    it 'lets a hunt override hunting_disable_room_descriptions, including with false' do
      expect(described_class.from_info({}, settings).disable_room_descriptions).to be true
      expect(described_class.from_info({ 'disable_room_descriptions' => false }, settings).disable_room_descriptions).to be false
    end

    it 'maps the remaining keys to their fields' do
      info = { :duration => 30, 'args' => ['x'], 'before' => ['b'], 'after' => ['a'], 'during' => ['d'],
               'stop_on' => ['Evasion'], 'stop_on_low' => ['Forging'], 'stop_on_encumbrance' => 3,
               'stop_on_burgle_cooldown' => true, 'prefer_buddies' => true, 'avoid_buddies' => false }

      expect(described_class.from_info(info, settings)).to have_attributes(
        duration: 30, args: ['x'], before_actions: ['b'], after_actions: ['a'], during_actions: ['d'],
        stop_on_high_skills: ['Evasion'], stop_on_low_skills: ['Forging'], stop_on_encumbrance: 3,
        stop_on_burgle_cooldown: true, prefer_buddies: true, avoid_buddies: false
      )
    end
  end
end
