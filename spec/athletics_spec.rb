# frozen_string_literal: true

require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

load_lic_class('athletics.lic', 'Athletics')

RSpec.describe Athletics do
  after(:each) { described_class.climbing = false }

  before(:each) do
    reset_data
    described_class.climbing = false

    allow(DRC).to receive(:wait_for_script_to_complete)
    allow(DRC).to receive(:bput)
    allow(DRC).to receive(:message)
    allow(DRCT).to receive(:walk_to).and_return(true)
    # Other spec files define their own top-level EquipmentManager; always
    # hand athletics the shared harness double, whatever loaded first.
    allow(EquipmentManager).to receive(:new).and_return(Harness::EquipmentManager.new)
  end

  describe '#outdoorsmanship_waiting' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@outdoorsmanship_rooms, [])
        a.instance_variable_set(:@settings, OpenStruct.new(held_athletics_items: []))
      end
    end

    context 'when skip_magic is enabled' do
      before do
        athletics.instance_variable_set(:@skip_magic, true)
      end

      it 'forwards skip_magic to the outdoorsmanship script' do
        expect(DRC).to receive(:wait_for_script_to_complete).with(
          'outdoorsmanship',
          [4, 'attempts=4', "room=#{Room.current.id}", 'rock', 'skip_magic']
        )
        athletics.outdoorsmanship_waiting(4)
      end
    end

    context 'when skip_magic is not set' do
      before do
        athletics.instance_variable_set(:@skip_magic, nil)
      end

      it 'passes an empty string for the skip_magic argument' do
        expect(DRC).to receive(:wait_for_script_to_complete).with(
          'outdoorsmanship',
          [3, 'attempts=3', "room=#{Room.current.id}", 'rock', '']
        )
        athletics.outdoorsmanship_waiting(3)
      end
    end

    context 'with outdoorsmanship rooms configured' do
      before do
        athletics.instance_variable_set(:@skip_magic, nil)
        athletics.instance_variable_set(:@outdoorsmanship_rooms, [5678, 9012])
      end

      it 'walks to a random room before starting outdoorsmanship' do
        expect(DRCT).to receive(:walk_to).with(satisfy { |id| [5678, 9012].include?(id) })
        athletics.outdoorsmanship_waiting(4)
      end
    end

    context 'when the outdoorsmanship room cannot be reached' do
      before do
        athletics.instance_variable_set(:@skip_magic, nil)
        athletics.instance_variable_set(:@outdoorsmanship_rooms, [5678])
        allow(DRCT).to receive(:walk_to).and_return(false)
      end

      it 'still trains outdoorsmanship where it stands' do
        expect(DRC).to receive(:wait_for_script_to_complete).with('outdoorsmanship', [4, 'attempts=4', "room=#{Room.current.id}", 'rock', ''])
        athletics.outdoorsmanship_waiting(4)
      end
    end

    context 'with no outdoorsmanship rooms configured' do
      before do
        athletics.instance_variable_set(:@skip_magic, nil)
        athletics.instance_variable_set(:@outdoorsmanship_rooms, [])
      end

      it 'does not walk to a room before starting outdoorsmanship' do
        expect(DRCT).not_to receive(:walk_to)
        athletics.outdoorsmanship_waiting(4)
      end
    end
  end

  describe '#done_training?' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@end_exp, 29)
      end
    end

    context 'when Athletics XP is below the target' do
      before { Harness::DRSkill._set_xp('Athletics', 15) }

      it 'returns false' do
        expect(athletics.done_training?).to be false
      end
    end

    context 'when Athletics XP meets the target' do
      before { Harness::DRSkill._set_xp('Athletics', 29) }

      it 'returns true' do
        expect(athletics.done_training?).to be true
      end
    end

    context 'when Athletics XP exceeds the target' do
      before { Harness::DRSkill._set_xp('Athletics', 34) }

      it 'returns true' do
        expect(athletics.done_training?).to be true
      end
    end
  end

  # ===========================================================================
  # #riverhaven_athletics specs
  #
  # Validates the Riverhaven climbing route: room visits, rank-gated
  # sections, and that it never falls back to crossing_athletics.
  # ===========================================================================
  describe '#riverhaven_athletics' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@end_exp, 29)
      end
    end

    before(:each) do
      allow(athletics).to receive(:move)
    end

    context 'at low rank (below 10)' do
      before do
        call_count = 0
        Harness::DRSkill._set_modrank('Athletics', 5)
        allow(athletics).to receive(:done_training?) { (call_count += 1) > 1 }
      end

      it 'walks the base route without the tree climb' do
        athletics.riverhaven_athletics

        expect(DRCT).to have_received(:walk_to).with(12821)
        expect(DRCT).to have_received(:walk_to).with(394)
        expect(DRCT).to have_received(:walk_to).with(602)
      end

      it 'skips the tree climb section' do
        athletics.riverhaven_athletics

        expect(DRCT).not_to have_received(:walk_to).with(51158)
        expect(DRCT).not_to have_received(:walk_to).with(491)
      end
    end

    context 'at rank 10 or above' do
      before do
        call_count = 0
        Harness::DRSkill._set_modrank('Athletics', 50)
        allow(athletics).to receive(:done_training?) { (call_count += 1) > 1 }
      end

      it 'includes the tree climb section' do
        athletics.riverhaven_athletics

        expect(DRCT).to have_received(:walk_to).with(51158)
        expect(DRCT).to have_received(:walk_to).with(491)
        expect(DRCT).to have_received(:walk_to).with(7839)
      end
    end

    context 'at rank 140 or above' do
      before do
        call_count = 0
        Harness::DRSkill._set_modrank('Athletics', 200)
        allow(athletics).to receive(:done_training?) { (call_count += 1) > 3 }
      end

      it 'includes the extended route' do
        athletics.riverhaven_athletics

        expect(DRCT).to have_received(:walk_to).with(11440)
        expect(DRCT).to have_received(:walk_to).with(7640)
      end
    end

    context 'at rank above 300' do
      before do
        call_count = 0
        Harness::DRSkill._set_modrank('Athletics', 400)
        allow(athletics).to receive(:done_training?) { (call_count += 1) > 1 }
        allow(athletics).to receive(:crossing_athletics)
      end

      it 'falls back to crossing_athletics for harder obstacles' do
        athletics.riverhaven_athletics

        expect(athletics).to have_received(:crossing_athletics)
      end

      it 'does not walk the Riverhaven route' do
        athletics.riverhaven_athletics

        expect(DRCT).not_to have_received(:walk_to).with(12821)
      end
    end
  end

  # ;trade runs ';athletics stationary' while a caravan leads you, so
  # stationary must never pick a routine that walks you somewhere else.
  describe '#train with stationary' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new(climbing_target: 'cliffs'))
        a.instance_variable_set(:@swimming_target, { 'rooms' => [1, 2] })
        a.instance_variable_set(:@climbing_target, { 'id' => 3, 'target' => 'wall' })
      end
    end
    let(:args) { OpenStruct.new(stationary: true) }

    before do
      %i[train_with_rope climb_cliffs climb_wyvern climb_branch climb_xalas swim_loop climb_practice
         crossing_athletics riverhaven_athletics].each { |routine| allow(athletics).to receive(routine) }
    end

    it 'climbs the rope in place when you have one, even with a climbing target set' do
      athletics.train(args, true, 'Crossing')
      expect(athletics).to have_received(:train_with_rope).with(true)
      expect(athletics).not_to have_received(:climb_cliffs)
    end

    it 'trains nothing and says why when you have no rope' do
      athletics.train(args, false, 'Crossing')
      expect(DRC).to have_received(:message).with(/needs a climbing rope/)
      %i[train_with_rope climb_cliffs swim_loop climb_practice crossing_athletics].each do |routine|
        expect(athletics).not_to have_received(routine)
      end
    end

    it 'still follows the climbing target without stationary (unchanged)' do
      athletics.train(OpenStruct.new, true, 'Crossing')
      expect(athletics).to have_received(:climb_cliffs)
    end
  end

  # The rope's name changes while it is animated, so every command for a rope
  # in hand names it by id. Verbatim, 2026-12-29: "CLIMB PRACTICE #136694032"
  # -> "Directing your attention toward your rope, the ends immediately begin
  # twitching."; "STUDY #136694032" -> "You recall that music activates the
  # enchantment on your knotted rope ...".
  describe 'rope references' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new(climbing_rope_adjective: 'climbing'))
      end
    end

    it 'names the rope in the right hand by its id' do
      $hand_ids = { 'climbing rope' => '136694032' }
      $right_hand = 'climbing rope'

      expect(athletics.rope_ref).to eq('#136694032')
    end

    it 'names the rope in the left hand by its id' do
      $hand_ids = { 'climbing rope' => '136694032' }
      $left_hand = 'climbing rope'

      expect(athletics.rope_ref).to eq('#136694032')
    end

    it 'keeps the id when the rope shows as a knotted rope' do
      $hand_ids = { 'knotted rope' => '136694032' }
      $right_hand = 'knotted rope'

      expect(athletics.rope_ref).to eq('#136694032')
    end

    it 'falls back to the adjective and noun when no hand holds a rope' do
      $hand_ids = { 'copper zills' => '555' }
      $right_hand = 'copper zills'

      expect(athletics.held_rope_ref).to be_nil
      expect(athletics.rope_ref).to eq('climbing rope')
    end

    it 'falls back to the adjective and noun when the held rope has no id' do
      $right_hand = 'climbing rope'

      expect(athletics.rope_ref).to eq('climbing rope')
    end

    it 'removes a worn rope by its id' do
      $worn_items = [OpenStruct.new(name: 'thickly woven stoneskin tweed climbing rope', noun: 'rope', id: '136694032')]

      expect(athletics.worn_rope_ref).to eq('#136694032')
    end

    it 'removes a worn rope by name when the worn list does not have it' do
      $worn_items = [OpenStruct.new(name: 'heavy rope', noun: 'rope', id: '42')]

      expect(athletics.worn_rope_ref).to eq('my climbing rope')
    end
  end

  # Held items (held_athletics_items) make a climb harder, but the rope needs
  # both hands, so they are only taken out for routines #train picks over it.
  describe '#trains_with_rope?' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@settings, OpenStruct.new(climbing_target: nil))
      end
    end

    before do
      %i[train_with_rope climb_cliffs climb_wyvern climb_branch climb_xalas swim_loop climb_practice
         crossing_athletics riverhaven_athletics shard_athletics].each { |routine| allow(athletics).to receive(routine) }
    end

    it 'is true with a rope and no route asked for, matching what #train picks' do
      athletics.train(OpenStruct.new, true, 'Shard')

      expect(athletics.trains_with_rope?(OpenStruct.new, true)).to be true
      expect(athletics).to have_received(:train_with_rope)
    end

    it 'is true for stationary with a rope, even with a climbing target set' do
      athletics.instance_variable_get(:@settings).climbing_target = 'cliffs'

      expect(athletics.trains_with_rope?(OpenStruct.new(stationary: true), true)).to be true
    end

    it 'is false without a rope' do
      expect(athletics.trains_with_rope?(OpenStruct.new, false)).to be false
      expect(athletics.trains_with_rope?(OpenStruct.new(stationary: true), false)).to be false
    end

    {
      'wyvern' => :climb_wyvern, 'undergondola' => :climb_branch, 'xalas' => :climb_xalas, 'cliffs' => :climb_cliffs
    }.each do |route, routine|
      it "is false for the #{route} argument, matching what #train picks" do
        args = OpenStruct.new(route => true)
        athletics.train(args, true, 'Shard')

        expect(athletics.trains_with_rope?(args, true)).to be false
        expect(athletics).to have_received(routine)
        expect(athletics).not_to have_received(:train_with_rope)
      end

      it "is false for climbing_target: #{route}, matching what #train picks" do
        athletics.instance_variable_get(:@settings).climbing_target = route
        athletics.train(OpenStruct.new, true, 'Shard')

        expect(athletics.trains_with_rope?(OpenStruct.new, true)).to be false
        expect(athletics).to have_received(routine)
        expect(athletics).not_to have_received(:train_with_rope)
      end
    end
  end

  # Runs the real entry point (Athletics.new): held items must never be taken
  # out only to be stowed again when the rope is picked.
  describe 'held athletics items at startup' do
    let(:commands) { [] }

    before do
      $test_settings = OpenStruct.new(
        held_athletics_items: %w[arrows bolts],
        athletics_outdoorsmanship_rooms: [],
        performance_pause: 0,
        hometown: 'Shard',
        have_climbing_rope: true
      )
      $test_data[:athletics] = OpenStruct.new(YAML.load_file(File.expand_path('../data/base-athletics.yaml', __dir__)))
      $parsed_args = OpenStruct.new(skip_magic: true, max: true)
      allow(DRC).to receive(:bput) { |command, *_matches| commands << command }
      %i[train_with_rope climb_cliffs].each { |routine| allow_any_instance_of(Athletics).to receive(routine) }
    end

    it 'leaves them put away when training with the rope' do
      Athletics.new

      expect(commands.grep(/arrows|bolts/)).to be_empty
    end

    it 'leaves them put away for stationary rope training' do
      $parsed_args = OpenStruct.new(skip_magic: true, stationary: true)
      Athletics.new

      expect(commands.grep(/arrows|bolts/)).to be_empty
    end

    it 'still holds and then stows them for a climbing route picked over the rope' do
      $test_settings.climbing_target = 'cliffs'
      Athletics.new

      expect(commands).to eq(['get my arrows', 'get my bolts', 'stow my arrows', 'stow my bolts'])
    end

    it 'still holds and then stows them without a rope' do
      $test_settings.have_climbing_rope = false
      allow_any_instance_of(Athletics).to receive(:shard_athletics)
      Athletics.new

      expect(commands).to eq(['get my arrows', 'get my bolts', 'stow my arrows', 'stow my bolts'])
    end
  end

  # Uses the real song ladder and rank table so the specs track data changes.
  describe 'climbing rope song' do
    let(:perform_data) { YAML.load_file(File.expand_path('../data/base-perform.yaml', __dir__)) }
    let(:song_list) { perform_data['perform_options'] }
    let(:climbing_song_ranks) { perform_data['climbing_song_ranks'] }
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@song_list, song_list)
        a.instance_variable_set(:@settings, OpenStruct.new(worn_instrument: 'zills'))
        a.instance_variable_set(:@climbs_without_progress, 0)
      end
    end

    before { Harness::DRSkill._reset }

    describe '#seed_climbing_song' do
      {
        0 => 'scales off-key', 12 => 'scales off-key', 44 => 'scales off-key', 45 => 'lullaby', 89 => 'lullaby',
        90 => 'lament', 108 => 'lament', 109 => 'hymn', 168 => 'hymn', 169 => 'polka', 219 => 'polka',
        220 => 'reel', 298 => 'reel', 299 => 'tarantella', 318 => 'tarantella', 319 => 'bolero',
        348 => 'bolero', 349 => 'nocturne', 1750 => 'nocturne'
      }.each do |rank, song|
        it "picks '#{song}' at Athletics rank #{rank}" do
          Harness::DRSkill._set_rank('Athletics', rank)
          athletics.seed_climbing_song(climbing_song_ranks)

          expect(UserVars.climbing_song).to eq(song)
        end
      end

      it 'only picks songs that are on the song ladder' do
        expect(climbing_song_ranks.values).to all(satisfy { |song| song_list.key?(song) })
      end

      it 'starts the song ladder at off-key scales, one step below halting scales' do
        expect(song_list.first).to eq(['scales off-key', 'scales halt'])
        expect(song_list.key('scales halt')).to eq('scales off-key')
      end

      it 'never starts a higher rank on an easier song' do
        songs = climbing_song_ranks.sort.map(&:last)
        ladder = song_list.keys

        expect(songs.map { |song| ladder.index(song) }).to eq(songs.map { |song| ladder.index(song) }.sort)
      end

      it 'switches to rope difficulty adjustments when it picks a song' do
        Harness::DRSkill._set_rank('Athletics', 12)
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song_offset).to be true
        expect(UserVars.climbing_song_seed).to eq('scales off-key')
      end

      it 'keeps a song adjusted within the same rank band and instrument' do
        Harness::DRSkill._set_rank('Athletics', 300)
        UserVars.climbing_song_seed = 'tarantella'
        UserVars.climbing_song_instrument = 'zills'
        UserVars.climbing_song = 'gavotte halt'
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('gavotte halt')
      end

      it 're-picks when the worn instrument changes' do
        Harness::DRSkill._set_rank('Athletics', 300)
        UserVars.climbing_song_seed = 'tarantella'
        UserVars.climbing_song_instrument = 'bells'
        UserVars.climbing_song = 'gavotte halt'
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('tarantella')
        expect(UserVars.climbing_song_instrument).to eq('zills')
      end

      it 're-picks when Athletics rank moves into a new band' do
        Harness::DRSkill._set_rank('Athletics', 319)
        UserVars.climbing_song_seed = 'tarantella'
        UserVars.climbing_song_instrument = 'zills'
        UserVars.climbing_song = 'gavotte halt'
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('bolero')
        expect(UserVars.climbing_song_seed).to eq('bolero')
      end

      it 're-picks a song stored before rank picking was tracked' do
        Harness::DRSkill._set_rank('Athletics', 500)
        UserVars.climbing_song = 'lament'
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('nocturne')
      end

      it 're-picks a stored song that is not on the song ladder' do
        Harness::DRSkill._set_rank('Athletics', 12)
        UserVars.climbing_song_seed = 'scales off-key'
        UserVars.climbing_song_instrument = 'zills'
        UserVars.climbing_song = 'scales offkey'
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('scales off-key')
      end

      it 're-picks after performance checksong clears the stored song' do
        Harness::DRSkill._set_rank('Athletics', 12)
        UserVars.climbing_song_seed = nil
        UserVars.climbing_song = nil
        athletics.seed_climbing_song(climbing_song_ranks)

        expect(UserVars.climbing_song).to eq('scales off-key')
      end
    end

    describe '#climbing_stalled?' do
      it 'alerts on the third climb in a row that teaches nothing' do
        UserVars.climbing_song = 'rondo'
        results = Array.new(3) { athletics.climbing_stalled?(0) }

        expect(results).to eq([false, false, true])
        expect(DRC).to have_received(:message).with(/no Athletics in 3 climbs while playing 'rondo'.*;performance checksong/).once
      end

      it 'starts counting again after a climb that teaches' do
        2.times { athletics.climbing_stalled?(0) }
        Harness::DRSkill._set_xp('Athletics', 1)
        athletics.climbing_stalled?(0)
        results = Array.new(2) { athletics.climbing_stalled?(1) }

        expect(results).to eq([false, false])
        expect(DRC).not_to have_received(:message)
      end
    end

    describe '#train_with_rope' do
      let(:athletics) do
        described_class.allocate.tap do |a|
          a.instance_variable_set(:@settings, OpenStruct.new(climbing_rope_adjective: 'climbing', worn_instrument: 'zills', safe_room: 1))
          a.instance_variable_set(:@end_exp, 29)
        end
      end
      let(:climb_commands) { [] }

      before do
        $test_data[:perform] = OpenStruct.new(perform_data)
        allow(DRCI).to receive(:exists?).and_return(true)
        allow(DRC).to receive(:play_song?).and_return(true)
        allow(DRC).to receive(:bput) do |command, *_matches|
          next "You're certain you can" unless command.start_with?('climb practice')

          climb_commands << command
          raise 'kept climbing past the stall limit' if climb_commands.size > 10

          Flags['climbing-finished'] = true
          learn_on_climb.call
          'Directing your attention toward your rope'
        end
      end

      context 'when climbs teach no Athletics' do
        let(:learn_on_climb) { -> {} }

        it 'stops after three climbs and alerts' do
          athletics.train_with_rope(true)

          expect(climb_commands.size).to eq(3)
          expect(DRC).to have_received(:message).with(/no Athletics in 3 climbs/)
          # The game already ended the last climb; STOP CLIMB would only get
          # "You weren't practicing your climbing skills anyway."
          expect(DRC).not_to have_received(:bput).with('stop climb', any_args)
          expect(described_class.climbing).to be false
        end
      end

      # Every command for the rope in hand names it by id (see 'rope references').
      context 'when the rope is in hand' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }

        before do
          $hand_ids = { 'climbing rope' => '136694032' }
          $right_hand = 'climbing rope'
          allow(DRCI).to receive(:stow_item?).and_return(true)
        end

        it 'studies and climbs it by id' do
          athletics.train_with_rope(true)

          expect(DRC).to have_received(:bput).with('study #136694032', any_args).at_least(:once)
          expect(DRC).not_to have_received(:bput).with('study climbing rope', any_args)
          expect(climb_commands).to all(eq('climb practice #136694032'))
          expect(climb_commands.size).to eq(3)
        end

        it 'stows it by id when it is not in the gear list' do
          athletics.train_with_rope(true)

          expect(DRCI).to have_received(:stow_item?).with('#136694032').once
        end
      end

      context 'when no hand holds the rope at the end' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }

        it 'gets it by name and puts nothing away by id' do
          allow(DRCI).to receive(:stow_item?)
          athletics.train_with_rope(true)

          expect(DRC).to have_received(:bput).with('get climbing rope', any_args)
          expect(DRCI).not_to have_received(:stow_item?)
        end
      end

      context 'when the rope is in the gear list' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }
        let(:rope) { OpenStruct.new(name: 'rope', adjective: 'climbing', container: "traveler's.pack") }
        let(:equipment_manager) { Harness::EquipmentManager.new }
        let(:order) { [] }

        before do
          $hand_ids = { 'climbing rope' => '136694032' }
          $right_hand = 'climbing rope'
          allow(EquipmentManager).to receive(:new).and_return(equipment_manager)
          allow(equipment_manager).to receive(:item_by_desc).with('climbing rope').and_return(rope)
          allow(equipment_manager).to receive(:get_item?).with(rope).and_return(true)
          allow(DRCI).to receive(:put_away_item?) { order << :gear }
          allow(DRCI).to receive(:tie_item?) { order << :gear }
          allow(DRCI).to receive(:wear_item?) { order << :gear }
          allow(DRCI).to receive(:stow_hands) { order << :stow }
        end

        it 'gets the rope from where its gear entry keeps it, not with a plain GET' do
          athletics.train_with_rope(true)

          expect(equipment_manager).to have_received(:get_item?).with(rope).once
          expect(DRC).not_to have_received(:bput).with('get climbing rope', any_args)
          expect(climb_commands.size).to eq(3)
        end

        it 'puts the rope in its container by id before stowing anything else' do
          athletics.train_with_rope(true)

          expect(DRCI).to have_received(:put_away_item?).with('#136694032', "traveler's.pack").once
          expect(order.last(2)).to eq(%i[gear stow])
          expect(DRC).not_to have_received(:message)
        end

        it 'ties the rope by id when its gear entry has tie_to' do
          rope.container = nil
          rope.tie_to = 'toolbelt'
          athletics.train_with_rope(true)

          expect(DRCI).to have_received(:tie_item?).with('#136694032', 'toolbelt').once
          expect(DRCI).not_to have_received(:put_away_item?)
        end

        it 'wears the rope by id when its gear entry is worn' do
          rope.worn = true
          athletics.train_with_rope(true)

          expect(DRCI).to have_received(:wear_item?).with('#136694032').once
          expect(DRCI).not_to have_received(:put_away_item?)
        end

        it 'wears the rope rather than tying it when its gear entry is worn and has tie_to, as EquipmentManager does' do
          rope.worn = true
          rope.tie_to = 'toolbelt'
          athletics.train_with_rope(true)

          expect(DRCI).to have_received(:wear_item?).with('#136694032').once
          expect(DRCI).not_to have_received(:tie_item?)
        end

        it 'stops and says why when the rope cannot be got from there' do
          allow(equipment_manager).to receive(:get_item?).with(rope).and_return(false)
          athletics.train_with_rope(true)

          expect(climb_commands).to be_empty
          expect(DRC).to have_received(:message).with(/could not get your climbing rope from where your gear: entry keeps it/)
        end

        it 'falls back to STOW and says why when the rope cannot be put back there' do
          allow(DRCI).to receive(:put_away_item?) do
            order << :gear
            false
          end
          athletics.train_with_rope(true)

          expect(DRC).to have_received(:message).with(/could not put your climbing rope where your gear: entry keeps it\. Stowing it instead/)
          expect(order.last(2)).to eq(%i[gear stow])
        end

        it 'puts nothing back when the rope is no longer in hand' do
          $right_hand = nil
          athletics.train_with_rope(true)

          expect(DRCI).not_to have_received(:put_away_item?)
        end
      end

      context 'when the script is stopped in the middle of a rope climb' do
        let(:learn_on_climb) { -> {} }

        it 'leaves the climb for the exit handler to stop' do
          climbing_started = false
          allow(DRC).to receive(:bput) do |command, *_matches|
            next "You're certain you can" unless command.start_with?('climb practice')

            climbing_started = true
            'Directing your attention toward your rope, the ends immediately begin twitching.'
          end
          # Killed while waiting for the climb to finish (after STUDY's pause).
          allow(athletics).to receive(:pause) { raise Interrupt if climbing_started }

          expect { athletics.train_with_rope(true) }.to raise_error(Interrupt)
          expect(described_class.climbing).to be true
        end
      end

      context 'when the safe room cannot be reached' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }

        before { allow(DRCT).to receive(:walk_to).and_return(false) }

        it 'trains with the rope where it stands, as before' do
          athletics.train_with_rope(false)

          expect(DRCT).to have_received(:walk_to).with(1)
          expect(climb_commands.size).to eq(3)
          expect(DRC).not_to have_received(:message)
        end
      end

      context 'when climbs teach Athletics' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }

        it 'trains to the goal without alerting' do
          athletics.train_with_rope(true)

          expect(climb_commands.size).to eq(3)
          expect(DRC).not_to have_received(:message)
        end
      end

      # Lines are fed through the registered Flags matchers the way Lich's
      # DRParser.check_events tests every server line (raw XML for Flags).
      context 'when a line arrives during a rope climb' do
        let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) } }
        let(:incoming) { [] }
        let(:finish_line) { 'You finish practicing your climbing.' }
        let(:restarts_before_finish) { [] }

        def deliver(line)
          Flags.matchers.each do |key, regexes|
            regexes.each do |regex|
              if (match = line.match(regex))
                Flags[key] = match
                break
              end
            end
          end
        end

        def climb_hearing(line)
          allow(DRC).to receive(:bput) do |command, *_matches|
            next "You're certain you can" unless command.start_with?('climb practice')

            restarts_before_finish << command if incoming.include?(finish_line)
            climb_commands << command
            raise 'kept climbing past the goal' if climb_commands.size > 10

            learn_on_climb.call
            incoming << line if climb_commands.size == 1
            incoming << finish_line
            'Directing your attention toward your rope'
          end
          allow(athletics).to receive(:pause) { deliver(incoming.shift) unless incoming.empty? }
          athletics.train_with_rope(true)
        end

        before do
          Harness::DRSkill._set_rank('Athletics', 300)
          UserVars.climbing_song_seed = nil
          UserVars.climbing_song = nil
        end

        it 'starts the next climb only after the game says the climb finished' do
          climb_hearing('Roundtime: 1 sec.')

          expect(restarts_before_finish).to be_empty
          expect(climb_commands.size).to eq(3)
        end

        # One climb reaches the goal, so later finished climbs can't move the song.
        context 'within a single climb' do
          let(:learn_on_climb) { -> { Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 30) } }

          before { allow(athletics).to receive(:climbing_stalled?).and_call_original }

          it 'plays an easier song after the game says the climb is too difficult' do
            climb_hearing('This climb is too difficult for you.')

            expect(UserVars.climbing_song).to eq('tarantella halt')
          end

          it 'plays a harder song after the game says the climb is no challenge' do
            climb_hearing('<pushBold/>This climb is no challenge at all, so you stop practicing.')

            expect(UserVars.climbing_song).to eq('bolero halt')
            expect(athletics).not_to have_received(:climbing_stalled?)
          end

          it 'tries one song harder after a climb that finished' do
            climb_hearing('Roundtime: 1 sec.')

            expect(UserVars.climbing_song).to eq('bolero halt')
            expect(athletics).to have_received(:climbing_stalled?).once
          end

          [
            '[General][Mallory] "This climb is too difficult"',
            '<pushStream id="thoughts"/>[General][Mallory] "This climb is too difficult"<popStream/>',
            'Mallory says, "This climb is no challenge at all, so you stop practicing"',
            %(<preset id='speech'>Mallory says</preset>, "This climb is no challenge at all, so you stop practicing"),
            'Mallory whispers, "This climb is too difficult"',
            '<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "This climb is no challenge at all, so you stop practicing"<popStream/>'
          ].each do |line|
            # Ignored: the climb ends on the game's own finish line (the stall
            # check runs), and only the after-finish probe moves the song.
            it "ignores the line when another player sends: #{line}" do
              climb_hearing(line)

              expect(athletics).to have_received(:climbing_stalled?).once
              expect(UserVars.climbing_song).to eq('bolero halt')
            end
          end
        end

        context 'when the climber is at the bottom of the song ladder' do
          # Verbatim: a 12-rank climber on zills, halting scales, 2026-12-28.
          let(:too_hard_line) { 'This climb is too difficult, so you stop practicing.  Your climbing rope coils back up neatly in your hand.' }

          before { Harness::DRSkill._set_rank('Athletics', 12) }

          it 'starts on off-key scales and tries one song harder after each finished climb' do
            played = []
            allow(DRC).to receive(:play_song?) { played << UserVars.climbing_song }
            climb_hearing('Roundtime: 1 sec.')

            expect(played).to eq(['scales off-key', 'scales halt', 'scales'])
            expect(climb_commands.size).to eq(3)
          end

          # Verbatim 2026-12-29: at 28 ranks, off-key scales climbs finished for
          # two minutes each and never said "no challenge".
          it 'goes back to the last song that worked after a too-difficult probe and stops probing' do
            played = []
            allow(DRC).to receive(:play_song?) { played << UserVars.climbing_song }
            lines = [finish_line, too_hard_line, finish_line, finish_line]
            allow(DRC).to receive(:bput) do |command, *_matches|
              next "You're certain you can" unless command.start_with?('climb practice')

              climb_commands << command
              raise 'kept climbing past the goal' if climb_commands.size > 10

              Harness::DRSkill._set_xp('Athletics', DRSkill.getxp('Athletics') + 10) unless lines[climb_commands.size - 1] == too_hard_line
              incoming << lines[climb_commands.size - 1]
              'Directing your attention toward your rope'
            end
            allow(athletics).to receive(:pause) { deliver(incoming.shift) unless incoming.empty? }
            athletics.train_with_rope(true)

            expect(played).to eq(['scales off-key', 'scales halt', 'scales off-key', 'scales off-key'])
            expect(UserVars.climbing_song).to eq('scales off-key')
          end

          it 'steps down from halting scales to off-key scales and keeps training' do
            UserVars.climbing_song_seed = 'scales off-key'
            UserVars.climbing_song_instrument = 'zills'
            UserVars.climbing_song = 'scales halt'
            climb_hearing(too_hard_line)

            expect(UserVars.climbing_song).to eq('scales off-key')
            expect(climb_commands.size).to eq(3)
            expect(DRC).not_to have_received(:message)
          end

          it 'stops and says why when even off-key scales is too difficult' do
            climb_hearing(too_hard_line)

            expect(climb_commands.size).to eq(1)
            expect(UserVars.climbing_song).to eq('scales off-key')
            expect(DRC).to have_received(:message).with(/too difficult for your Athletics even with the easiest song \('scales off-key'\) on your zills/).once
            # "...so you stop practicing." The game ended the climb itself.
            expect(DRC).not_to have_received(:bput).with('stop climb', any_args)
            expect(described_class.climbing).to be false
          end
        end

        [
          '[General][Mallory] "You finish practicing your climbing"',
          'Mallory says, "The rope\'s will quickly fades away"',
          '<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "Your focus diverts away from the rope"<popStream/>'
        ].each do |line|
          it "keeps waiting for the climb to finish when another player sends: #{line}" do
            climb_hearing(line)

            expect(restarts_before_finish).to be_empty
          end
        end
      end
    end
  end

  # The exit handler runs whenever the script stops: at the end of a run, or
  # when another script kills it mid-climb.
  describe '.stop_climb_on_exit' do
    before { allow(described_class).to receive(:put) }

    it 'stops a practice climb that is still running' do
      described_class.climbing = true
      described_class.stop_climb_on_exit

      expect(described_class).to have_received(:put).with('stop climb').once
      expect(described_class.climbing).to be false
    end

    it 'sends nothing when no climb is running' do
      described_class.stop_climb_on_exit

      expect(described_class).not_to have_received(:put)
    end
  end

  describe '#climb_practice' do
    let(:athletics) do
      described_class.allocate.tap do |a|
        a.instance_variable_set(:@end_exp, 29)
        a.instance_variable_set(:@performance_pause, 0)
      end
    end
    let(:incoming) { [] }
    let(:climbs) { [] }
    let(:finish_line) { 'You finish practicing your climbing.' }

    # Feeds each line through the registered Flags matchers the way Lich's
    # DRParser.check_events tests every server line (raw XML for Flags).
    def deliver(line)
      Flags.matchers.each do |key, regexes|
        regexes.each do |regex|
          if (match = line.match(regex))
            Flags[key] = match
            break
          end
        end
      end
    end

    def practice_hearing(line)
      allow(DRC).to receive(:bput) do |command, *_matches|
        next 'You stop practicing your climbing skills.' unless command.start_with?('climb practice')

        climbs << command
        raise 'kept climbing past the goal' if climbs.size > 5

        incoming << line << finish_line
        'You begin to practice your climbing skills.'
      end
      # Athletics is learned when the game's climb finishes.
      allow(athletics).to receive(:pause) do
        next if incoming.empty?

        heard = incoming.shift
        Harness::DRSkill._set_xp('Athletics', 30) if heard == finish_line
        deliver(heard)
      end
      athletics.climb_practice(1, 'wall')
    end

    it 'stops climbing when the game says it is engaged in combat' do
      practice_hearing('You are engaged in combat!')

      expect(DRC).not_to have_received(:bput).with('stop climb', any_args)
      expect(DRSkill.getxp('Athletics')).to eq(0)
    end

    it 'finishes the climb when the game says so' do
      practice_hearing('Roundtime: 1 sec.')

      expect(climbs.size).to eq(1)
      expect(DRC).not_to have_received(:bput).with('stop climb', any_args)
      expect(described_class.climbing).to be false
      expect(DRSkill.getxp('Athletics')).to eq(30)
    end

    it 'stops a climb still running when Athletics reaches the goal' do
      allow(DRC).to receive(:bput) do |command, *_matches|
        climbs << command if command.start_with?('climb practice')
        'You begin to practice your climbing skills.'
      end
      allow(athletics).to receive(:pause) { Harness::DRSkill._set_xp('Athletics', 30) }
      athletics.climb_practice(1, 'wall')

      expect(climbs.size).to eq(1)
      expect(DRC).to have_received(:bput).with('stop climb', any_args).once
      expect(described_class.climbing).to be false
    end

    it 'leaves a climb interrupted by combat for the exit handler to stop' do
      practice_hearing('You are engaged in combat!')

      expect(described_class.climbing).to be true
    end

    [
      '[General][Mallory] "You are engaged in combat"',
      '<pushStream id="thoughts"/>[General][Mallory] "You are engaged in combat"<popStream/>',
      'Mallory says, "You are engaged in combat"',
      %(<preset id='speech'>Mallory says</preset>, "You finish practicing your climbing"),
      'Mallory whispers, "You are engaged in combat"',
      '<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "You finish practicing your climbing"<popStream/>'
    ].each do |line|
      it "keeps climbing until the game's own reply when another player sends: #{line}" do
        practice_hearing(line)

        expect(climbs.size).to eq(1)
        expect(DRC).not_to have_received(:bput).with('stop climb', any_args)
        expect(DRSkill.getxp('Athletics')).to eq(30)
      end
    end
  end

  # ===========================================================================
  # Training walks
  #
  # Each routine repeats walks until Athletics is trained. When a walk fails
  # (DRCT.walk_to returns false, e.g. the room can't be reached or the current
  # room can't be resolved), the script must stop instead of repeating walks
  # that go nowhere. These run the real script entry point (Athletics.new) with
  # the real room data, and Athletics XP that never rises unless a spec says so.
  # ===========================================================================
  describe 'training walks' do
    let(:walks) { [] }
    let(:stopped_message) { "Athletics: could not reach room #{walks.last}. Stopping athletics training." }

    before do
      $test_settings = OpenStruct.new(
        held_athletics_items: ['gloves'],
        athletics_outdoorsmanship_rooms: [],
        performance_pause: 0,
        hometown: 'Crossing'
      )
      $test_data[:athletics] = OpenStruct.new(YAML.load_file(File.expand_path('../data/base-athletics.yaml', __dir__)))
      $parsed_args = OpenStruct.new(skip_magic: true)

      # A routine left training in the wrong room can wait forever for a climb
      # that never started. Fail the example instead of hanging the suite.
      pauses = 0
      allow_any_instance_of(Athletics).to receive(:pause) do
        raise 'paused 100 times without finishing' if (pauses += 1) > 100
      end
    end

    # Walk number `at` fails; every walk before it succeeds. Any walk after the
    # failed one raises, so code that keeps looping fails the example instead
    # of hanging the suite.
    def fail_walk(at:)
      allow(DRCT).to receive(:walk_to) do |room|
        raise "walked to #{room} after the walk to #{walks.last} failed" if walks.size >= at

        walks << room
        walks.size < at
      end
    end

    # Every walk succeeds; Athletics is trained once the walk to `room` is done.
    def train_after_walk_to(room)
      allow(DRCT).to receive(:walk_to) do |target|
        raise 'walked 50 times without finishing' if walks.size >= 50

        walks << target
        Harness::DRSkill._set_xp('Athletics', 34) if target == room
        true
      end
    end

    shared_examples 'stops at the failed walk' do |expected_walks|
      it "walks #{expected_walks.join(', ')} and stops" do
        expect { Athletics.new }.not_to raise_error
        expect(walks).to eq(expected_walks)
      end

      it 'says which room it could not reach' do
        Athletics.new
        expect(DRC).to have_received(:message).with(stopped_message)
      end

      it 'stows the held athletics items after stopping' do
        commands = []
        allow(DRC).to receive(:bput) { |command, *_matches| commands << command }
        Athletics.new
        expect(commands.last).to eq('stow my gloves')
      end
    end

    context 'when swimming and the second room cannot be reached' do
      before do
        $test_settings.swimming_target = 'arthe_dale'
        fail_walk(at: 2)
      end

      it_behaves_like 'stops at the failed walk', [19_069, 19_071]
    end

    context 'when swimming at low rank in Crossing and the first room cannot be reached' do
      before do
        Harness::DRSkill._set_modrank('Athletics', 20)
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [19_069]
    end

    context 'when climbing the cliffs and the first room cannot be reached' do
      before do
        $test_settings.climbing_target = 'cliffs'
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [9525]
    end

    context 'when climbing the wyvern cliffs and a room partway round cannot be reached' do
      before do
        $parsed_args.wyvern = true
        fail_walk(at: 3)
      end

      it_behaves_like 'stops at the failed walk', [19_464, 9607, 11_126]
    end

    context 'when climbing undergondola above 540 and a room in the loop cannot be reached' do
      before do
        $parsed_args.undergondola = true
        Harness::DRSkill._set_modrank('Athletics', 600)
        fail_walk(at: 4)
      end

      it_behaves_like 'stops at the failed walk', [9607, 9515, 2245, 9607]
    end

    context 'when climbing xalas and a room on the second lap cannot be reached' do
      before do
        $parsed_args.xalas = true
        fail_walk(at: 4)
      end

      it_behaves_like 'stops at the failed walk', [6154, 12_838, 6154, 12_838]

      it 'trained outdoorsmanship once, between the laps' do
        Athletics.new
        expect(DRC).to have_received(:wait_for_script_to_complete).with('outdoorsmanship', any_args).once
      end
    end

    context 'when climbing in Riverhaven and a room on the route cannot be reached' do
      before do
        $test_settings.hometown = 'Riverhaven'
        Harness::DRSkill._set_modrank('Athletics', 5)
        fail_walk(at: 3)
      end

      it_behaves_like 'stops at the failed walk', [12_821, 13_755, 14_723]
    end

    context 'when climbing in Crossing and the first obstacle room cannot be reached' do
      before do
        Harness::DRSkill._set_modrank('Athletics', 100)
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [835]

      it 'does not try the climb in the wrong room' do
        Athletics.new
        expect(DRC).not_to have_received(:bput).with('climb embrasure', any_args)
      end
    end

    context 'when climbing in Shard and the first obstacle room cannot be reached' do
      before do
        $test_settings.hometown = 'Shard'
        Harness::DRSkill._set_modrank('Athletics', 100)
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [2544]
    end

    # Shard repeats climb_cliffs inside its own loop, so the stop has to end
    # both loops, not just climb_cliffs.
    context 'when Shard climbs the cliffs and the first room cannot be reached' do
      before do
        $test_settings.hometown = 'Shard'
        Harness::DRSkill._set_modrank('Athletics', 300)
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [9525]
    end

    context 'when swimming in Hibarnhvidar and the return to the bank cannot be reached' do
      before do
        $test_settings.hometown = 'Hibarnhvidar'
        fail_walk(at: 2)
      end

      it_behaves_like 'stops at the failed walk', [4155, 4155]
    end

    # Ratha repeats climb_practice inside its own loop.
    context 'when climbing in Ratha and the practice room cannot be reached' do
      before do
        $test_settings.hometown = 'Ratha'
        fail_walk(at: 1)
      end

      it_behaves_like 'stops at the failed walk', [5287]

      it 'does not hide or practice in the wrong room' do
        allow(DRC).to receive(:hide?).and_return(true)
        Athletics.new
        expect(DRC).not_to have_received(:hide?)
        expect(DRC).not_to have_received(:bput).with('climb practice rock gorge', any_args)
      end
    end

    context 'when every walk succeeds' do
      it 'swims each room once and finishes, without a stop message' do
        $test_settings.swimming_target = 'arthe_dale'
        train_after_walk_to(19_066)

        Athletics.new

        expect(walks).to eq([19_069, 19_071, 19_067, 19_066])
        expect(DRC).not_to have_received(:message)
      end

      it 'climbs the cliffs route once and finishes, without a stop message' do
        $test_settings.climbing_target = 'cliffs'
        train_after_walk_to(2900)

        Athletics.new

        expect(walks).to eq([9525, 9609, 9607, 2900])
        expect(DRC).not_to have_received(:message)
      end
    end

    context 'when walk_to reports false but the character is in the room' do
      before do
        $test_settings.swimming_target = 'arthe_dale'
        # lich-5 releases without elanthia-online/lich-5#1749 return false after
        # a one-step walk out of a room they couldn't identify, although the
        # step reached the target room.
        allow(DRCT).to receive(:walk_to) do |room|
          raise 'walked 50 times without finishing' if walks.size >= 50

          walks << room
          allow(Room).to receive(:current).and_return(OpenStruct.new(id: room))
          Harness::DRSkill._set_xp('Athletics', 34) if room == 19_066
          false
        end
      end

      it 'counts the walk as arrived and keeps training' do
        Athletics.new

        expect(walks).to eq([19_069, 19_071, 19_067, 19_066])
        expect(DRC).not_to have_received(:message)
      end
    end

    context 'when walk_to reports false and the character is in another room' do
      it 'stops at the failed walk' do
        $test_settings.swimming_target = 'arthe_dale'
        fail_walk(at: 1)
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 19_071))

        Athletics.new

        expect(walks).to eq([19_069])
        expect(DRC).to have_received(:message).with(stopped_message)
      end
    end

    context 'when the current room is unknown and walk_to reports false' do
      it 'stops at the failed walk' do
        $test_settings.swimming_target = 'arthe_dale'
        fail_walk(at: 1)
        allow(Room).to receive(:current).and_return(nil)

        expect { Athletics.new }.not_to raise_error
        expect(walks).to eq([19_069])
        expect(DRC).to have_received(:message).with(stopped_message)
      end
    end

    context 'when a room id comes from a data file as a string' do
      it 'compares it with the current room as a number' do
        $test_settings.climbing_target = 'silverwater_ladder'
        $test_data[:athletics].practice_options['silverwater_ladder']['id'] = '6119'
        allow(DRCT).to receive(:walk_to) do |room|
          raise "walked to #{room} again" unless walks.empty?

          walks << room
          false
        end
        allow(Room).to receive(:current).and_return(OpenStruct.new(id: 6119))
        Harness::DRSkill._set_xp('Athletics', 34)

        Athletics.new

        expect(walks).to eq(['6119'])
        expect(DRC).not_to have_received(:message)
      end
    end

    context 'when athletics is started again after a run stopped' do
      it 'tries the walk again and stops again, keeping nothing between runs' do
        $test_settings.swimming_target = 'arthe_dale'
        allow(DRCT).to receive(:walk_to) do |room|
          raise "walked to #{room} again within one run" if walks.size >= 2

          walks << room
          false
        end

        2.times { Athletics.new }

        expect(walks).to eq([19_069, 19_069])
        expect(DRC).to have_received(:message).with(stopped_message).twice
      end
    end
  end
end
