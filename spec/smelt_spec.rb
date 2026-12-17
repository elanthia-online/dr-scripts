# frozen_string_literal: true

require 'ostruct'
require 'time'

require_relative 'spec_helper'

load_lic_class('smelt.lic', 'Smelt')

RSpec.describe Smelt do
  let(:smelter) do
    Smelt.allocate.tap do |s|
      s.instance_variable_set(:@rod, 'stirring rod')
      s.instance_variable_set(:@bag, 'odaj')
      s.instance_variable_set(:@belt, nil)
    end
  end

  # The forge room Saelia smelted in on 2026-12-04, as its links list it.
  let(:forge_loot) do
    [
      OpenStruct.new(id: '77849', noun: 'bucket', name: 'large waste bucket'),
      OpenStruct.new(id: '77848', noun: 'fuel', name: 'pile of fuel'),
      OpenStruct.new(id: '77847', noun: 'cutter', name: 'ingot cutter'),
      OpenStruct.new(id: '77846', noun: 'crucible', name: 'granite crucible')
    ]
  end

  let(:held) { { 'stirring rod' => '8678372', 'flux' => '8678600', 'bellows' => '8678374', 'tongs' => '8678373', 'shovel' => '8678375' } }
  let(:sent) { [] }

  # Plays +replies+ to the bput calls in order, recording each command.
  def reply_with(*replies)
    allow(DRC).to receive(:bput) do |command, *_matches|
      sent << command
      replies.shift || 'roundtime'
    end
  end

  before do
    $room_loot = forge_loot
    allow(smelter).to receive(:swap_tool)
    allow(smelter).to receive(:waitrt?)
    allow(DRCI).to receive(:held_id) { |name| held[name] }
    Flags['smelt-done'] = nil
  end

  after { $room_loot = nil }

  it 'stirs the crucible by its room id with the rod by its id' do
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end

  it 'pours the flux by id into the crucible by id, then stirs' do
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour #8678600 in #77846', 'stir #77846 with #8678372'])
  end

  it 'turns the crucible, pushes the bellows and shovels the fuel pile by id' do
    reply_with('clumps of molten metal', 'flickers and is unable to consume', 'needs more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'turn #77846 with #8678372', 'push #8678374', 'push #77848 with #8678375'])
  end

  it 'pushes the fuel with the adjustable tongs when the setup has them' do
    reply_with('needs some more fuel', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373'])
  end

  # The command used to keep naming the tongs after swapping to the shovel.
  it 'retries the fuel with the shovel it swapped to when the tongs will not push' do
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
  end

  it 'stops instead of looping when the shovel will not push the fuel either' do
    messages = []
    allow(DRC).to receive(:message) { |text| messages << text }
    reply_with('needs more fuel', 'think pushing that would have any effect', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod', true)

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678373', 'push #77848 with #8678375'])
    expect(messages).to eq(['*** The shovel will not push the fuel either. Stopping the smelt; tend the forge by hand. ***'])
  end

  it 'stops at once when a plain shovel will not push the fuel' do
    allow(DRC).to receive(:message)
    reply_with('needs more fuel', 'think pushing that would have any effect', 'You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372', 'push #77848 with #8678375'])
  end

  it 'falls back to the nouns when the room has no links and the hands give no id' do
    $room_loot = []
    allow(DRCI).to receive(:held_id).and_return(nil)
    reply_with('roundtime', 'You can only mix a crucible')
    smelter.work(:pour, 'flux')

    expect(sent).to eq(['pour my flux in crucible', 'stir crucible with my stirring rod'])
  end

  it 'names the crucible by noun when the room has two' do
    $room_loot = forge_loot + [OpenStruct.new(id: '77850', noun: 'crucible', name: 'iron crucible')]
    reply_with('You can only mix a crucible')
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir crucible with #8678372'])
  end

  it 'stops when the smelting is done' do
    allow(DRC).to receive(:bput) do |command, *_|
      sent << command
      Flags['smelt-done'] = true
      'roundtime'
    end
    smelter.work(:stir, 'stirring rod')

    expect(sent).to eq(['stir #77846 with #8678372'])
  end

  # The READ/MARK protocol is lich-5's (DRCC); smelt names the notice and
  # decides what each outcome means.
  describe 'private forge rental' do
    let(:notice) { OpenStruct.new(id: '77841', noun: 'notice', name: 'prominent notice') }
    let(:messages) { [] }

    before do
      $room_loot = forge_loot + [notice]
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(DRCC).to receive(:renew_private_forge_rental).and_return(:renewed)
    end

    # The startup check runs only in a private forge (DRCC.in_private_forge?).
    { true => 'checks', false => 'does not check' }.each do |inside, does|
      it "#{does} the rental at the start when DRCC.in_private_forge? is #{inside}" do
        $test_settings = OpenStruct.new(crafting_container: 'odaj', crafting_items_in_container: [], forging_belt: nil,
                                        forging_tools: ['stirring rod'], adjustable_tongs: false)
        $parsed_args = OpenStruct.new(refine: nil)
        allow(smelter).to receive(:work)
        allow(smelter).to receive(:check_rental)
        allow(DRCC).to receive(:in_private_forge?).and_return(inside)
        smelter.send(:initialize)

        if inside
          expect(smelter).to have_received(:check_rental)
        else
          expect(smelter).not_to have_received(:check_rental)
        end
      end
    end

    it 'reads the notice by id and renews by id when under ten minutes are left' do
      expect(DRCC).to receive(:private_forge_rental_minutes_left).with('#77841').and_return(4)
      smelter.check_rental

      expect(DRCC).to have_received(:renew_private_forge_rental).with('#77841')
      expect(messages).to be_empty
    end

    it 'names the notice by noun when the room has no link for it' do
      $room_loot = forge_loot
      expect(DRCC).to receive(:private_forge_rental_minutes_left).with('notice').and_return(4)
      smelter.check_rental

      expect(DRCC).to have_received(:renew_private_forge_rental).with('notice')
    end

    it 'leaves a rental with ten minutes or more alone' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(10)
      smelter.check_rental

      expect(DRCC).not_to have_received(:renew_private_forge_rental)
    end

    it 'does nothing when the notice can not be read' do
      allow(DRCC).to receive(:private_forge_rental_minutes_left).and_return(nil)
      smelter.check_rental

      expect(DRCC).not_to have_received(:renew_private_forge_rental)
      expect(messages).to be_empty
    end

    it 'reports nothing when the rental is renewed' do
      expect(smelter.renew_rental).to be(true)
      expect(messages).to be_empty
    end

    {
      no_coin: 'not enough coin on hand',
      no_notice: 'no notice here',
      no_reply: 'no reply'
    }.each do |outcome, reason|
      it "says so on :#{outcome} and carries on" do
        allow(DRCC).to receive(:renew_private_forge_rental).and_return(outcome)

        expect(smelter.renew_rental).to be(false)
        expect(messages).to eq(["*** Could not renew the private forge rental (#{reason}). MARK NOTICE by hand before it runs out. ***"])
      end
    end

    it 'renews mid-smelt on the game warning, then keeps stirring' do
      Flags['smelt-rental-warning'] = ['[You have less than 10 minutes remaining.  If you wish to renew your rental, simply MARK NOTICE to signal the sentry.]']
      reply_with('Roundtime: 12 sec.', 'You can only mix a crucible')
      smelter.work(:stir, 'stirring rod')

      expect(sent).to eq(['stir #77846 with #8678372', 'stir #77846 with #8678372'])
      expect(DRCC).to have_received(:renew_private_forge_rental).with('#77841').once
      expect(Flags['smelt-rental-warning']).to be_falsey
    end

    # The rental protocol and the private forge title live in lich-5 DRCC (#8221).
    it 'keeps no copy of the DRCC private forge rental lines' do
      %i[PRIVATE_FORGE_TITLE RENTAL_EXPIRE_PATTERN RENTAL_NOT_FOUND_PATTERNS RENTAL_WARNING_PATTERN RENTAL_RENEW_SUCCESS_PATTERN
         RENTAL_RENEW_NO_COIN_PATTERN RENTAL_RENEW_FAILURE_PATTERNS].each do |name|
        expect(Smelt.const_defined?(name, false)).to be(false), "Smelt::#{name} is defined"
      end
      %i[private_forge? rental_minutes_left eastern_utc_offset].each do |name|
        expect(Smelt.method_defined?(name)).to be(false), "Smelt##{name} is defined"
      end
    end
  end
end
