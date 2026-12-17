# frozen_string_literal: true

# Combat-trainer spec suite.
#
# Organized by class under test, each section uses a focused builder
# that exposes only the fields that matter for that test group.
# Tests are split into two categories per method:
#   - Validation: confirms expected behavior for known-good inputs
#   - Bug-finding: probes nil settings, state mutation across calls,
#     type mismatches, side-effect leakage, and boundary conditions

require 'ostruct'
require 'yaml'

require_relative 'spec_helper'

# -- Module stubs --
# Each stub provides the minimum interface combat-trainer calls.
# Methods default to safe no-ops; tests override via allow().

# The generic UserVars store lives in the harness (Harness::UserVars); reopen it
# here to add combat-trainer's one domain default: moons reads back an empty
# visible set so the slivers specs see { 'visible' => [] } when it is unset.
# _set_moons mirrors the helper those specs call. Everything else (sun, discerns,
# friends, warhorn, almanac_last_use, ...) is handled by the shared store.
class Harness::UserVars
  class << self
    def moons
      _store[:moons] || { 'visible' => [] }
    end

    def _set_moons(val)
      _store[:moons] = val
    end
  end
end

# Reopen the harness DRSpells (do NOT shadow with a fresh top-level class --
# a fresh class would lose active_spells/_set_active_spells that several specs
# rely on). Add known_spells and slivers backed by their own class vars, and
# extend _reset to clear them too. Code under test resolves DRSpells to
# Harness::DRSpells via the include, so this is the single shared class.
class Harness::DRSpells
  @@_known_spells = {}
  @@_slivers = false

  def self.known_spells = @@_known_spells
  def self._set_known_spells(val) = (@@_known_spells = val)
  def self.slivers = @@_slivers
  def self._set_slivers(val) = (@@_slivers = val)

  class << self
    alias_method(:_orig_reset, :_reset) unless method_defined?(:_orig_reset)
    def _reset
      _orig_reset
      @@_known_spells = {}
      @@_slivers = false
    end
  end
end

$HUNTING_BUDDY = nil
$COMBAT_TRAINER = nil
$debug_mode_ct = false
$ORDINALS = %w[first second third fourth fifth sixth seventh eighth ninth tenth]

$martial_skills ||= ['Brawling']
$edged_skills ||= ['Small Edged', 'Large Edged', 'Twohanded Edged']
$blunt_skills ||= ['Small Blunt', 'Large Blunt', 'Twohanded Blunt']
$staff_skills ||= ['Staves']
$polearm_skills ||= ['Polearms']
$melee_skills ||= $edged_skills + $blunt_skills + $staff_skills + $polearm_skills + ['Melee Mastery']
$thrown_skills ||= ['Heavy Thrown', 'Light Thrown', 'Missile Mastery']
$twohanded_skills ||= ['Twohanded Edged', 'Twohanded Blunt']
$aim_skills ||= ['Bow', 'Slings', 'Crossbow']
$ranged_skills ||= $thrown_skills + $aim_skills + ['Missile Mastery']
$non_dance_skills ||= $ranged_skills + ['Brawling', 'Offhand Weapon']
$tactics_actions ||= %w[bob weave circle]
$weapon_buffs ||= ['Ignite', "Rutilor's Edge", 'Resonance']

# CTGameLine first, as in the script: LootProcess's class body reads CTGameLine::LINE_START.
load_lic_module('combat-trainer.lic', 'CTGameLine')
load_lic_class('combat-trainer.lic', 'LootProcess')
load_lic_class('combat-trainer.lic', 'GameState')
load_lic_class('combat-trainer.lic', 'SetupProcess')
load_lic_class('combat-trainer.lic', 'ManipulateProcess')
load_lic_class('combat-trainer.lic', 'AttackProcess')
load_lic_class('combat-trainer.lic', 'AbilityProcess')
load_lic_class('combat-trainer.lic', 'SafetyProcess')
load_lic_class('combat-trainer.lic', 'SpellProcess')
load_lic_class('combat-trainer.lic', 'PetProcess')
load_lic_class('combat-trainer.lic', 'TrainerProcess')
load_lic_class('combat-trainer.lic', 'CombatTrainer')
load_lic_module('combat-trainer.lic', 'CTTargets')
load_lic_module('combat-trainer.lic', 'CTChildScript')

# Shared setup for combat-trainer tests that need game state stubs.
# Include in each describe block via: before(:each) { ct_setup }
def ct_setup
  DRSpells._set_known_spells({})
  DRSpells._set_slivers(false)
  UserVars.moons = { 'visible' => [] }
  UserVars.sun = { 'night' => false, 'day' => true }
  UserVars.discerns = {}
  UserVars.friends = []
  $HUNTING_BUDDY = double('HuntingBuddy', stop_hunting: nil)
  $COMBAT_TRAINER = double('CombatTrainer', stop: nil)
  $right_hand = nil
  $left_hand = nil
end

# ct_setup's $HUNTING_BUDDY and $COMBAT_TRAINER doubles expire with their
# example, so clear both after every example in this file. Left set, they
# reach later spec files: hunting-buddy's #hunt sends a stop through
# $COMBAT_TRAINER when its Script.running? stub reports combat-trainer
# running, and touching an expired double fails that example (seed 40917 on
# hunting_buddy_spec). An after hook filtered to this file, so neither its
# order nor other files' examples are affected (unlike a config.before; see
# spec_helper).
RSpec.configure do |config|
  config.after(:each, file_path: %r{/combat_trainer_spec\.rb\z}) do
    $HUNTING_BUDDY = nil
    $COMBAT_TRAINER = nil
  end
end

# -- Top-level helpers from the merged warhorn/egg spec --
# These are used by the warhorn AbilityProcess describe block below.
# Other describe blocks shadow build_game_state with their own scoped
# definitions, so these top-level versions only apply where no scoped
# version exists.
def build_ability_process(**overrides)
  instance = AbilityProcess.allocate
  defaults = {
    warhorn_nouns: [],
    egg_count: 0,
    warhorn_or_egg: [],
    warhorn_items: [],
    egg_ids: [],
    item_cooldowns: {},
    warhorn_cooldown: 1200
  }
  defaults.merge(overrides).each do |k, v|
    instance.instance_variable_set(:"@#{k}", v)
  end
  instance
end

def build_game_state(**attrs)
  defaults = {
    currently_whirlwinding: false
  }
  state = instance_double(GameState, defaults.merge(attrs))
  allow(state).to receive(:sheath_whirlwind_offhand)
  allow(state).to receive(:wield_whirlwind_offhand)
  state
end

# A hand as Lich reports it: +name+ is GameObj's short name (e.g.
# "mammoth-tusk warhorn"), +noun+ its last word; an empty hand is an "Empty"
# placeholder with a nil id, never nil.
#
# @param id [String, nil] game ID of the held item, or nil for an empty hand
# @param name [String, nil] short name of the held item
# @return [OpenStruct]
def hand_object(id = nil, name = nil)
  return OpenStruct.new(id: nil, noun: 'Empty', name: 'Empty') unless id

  OpenStruct.new(id: id, noun: name.split.last, name: name)
end

# Stubs both hands with live state that #take_into_hand and the stubbed
# DRCI.stow_item?/wear_item? change, following the game's rules: a fetched
# item goes to the right hand if it is free, else the left; stowing or
# wearing an item by "#id" empties its hand.
#
# @param right [Array(String, String), nil] [id, short name] held in the right hand
# @param left [Array(String, String), nil] [id, short name] held in the left hand
# @return [Hash{Symbol=>OpenStruct}] the live hands, keyed :right and :left
def stub_hands(right: nil, left: nil)
  hands = { right: hand_object(*right), left: hand_object(*left) }
  allow(GameObj).to receive(:right_hand) { hands[:right] }
  allow(GameObj).to receive(:left_hand) { hands[:left] }
  put_away = lambda do |ref|
    slot = hands.key(hands.values.find { |hand| "##{hand.id}" == ref })
    hands[slot] = hand_object if slot
    true
  end
  allow(DRCI).to receive(:stow_item?, &put_away)
  allow(DRCI).to receive(:wear_item?, &put_away)
  hands
end

# The game putting a fetched item in a hand: the right one if free, else the
# left.
#
# @param hands [Hash{Symbol=>OpenStruct}] live hands from #stub_hands
# @param id [String] game ID of the fetched item
# @param name [String] its short name
# @return [true] so it can end a stubbed DRCI.get_item?/remove_item? block
def take_into_hand(hands, id, name)
  slot = hands[:right].id.nil? ? :right : :left
  hands[slot] = hand_object(id, name)
  true
end

# ===================================================================
# GameState -- the stances setting
# A bad stances entry used to call exit inside GameState.new, before
# $COMBAT_TRAINER was usable, after rewriting the settings' own arrays, with
# a message that named neither the weapon skill nor the bad entry; under
# hunting-buddy the character then stood in the hunting room for the whole
# hunt. GameState now warns, drops the entry and keeps going.
# ===================================================================
RSpec.describe GameState, 'stances setting' do
  before(:each) do
    ct_setup
    allow(DRC).to receive(:message)
  end

  # Builds a real GameState from the few settings its initialize needs, with
  # the given stances setting.
  def game_state_with_stances(stances)
    settings = OpenStruct.new(damaris_weapon_sets: {}, stances: stances, weapon_training: {},
                              charged_maneuvers: {}, doublestrike_trainables: [], aiming_trainables: [])
    game_state = GameState.allocate
    # initialize reads @aiming_trainables before it assigns it.
    game_state.instance_variable_set(:@aiming_trainables, [])
    game_state.send(:initialize, settings, double('EquipmentManager'))
    game_state
  end

  it 'warns naming the weapon skill, the bad entry and the valid names, keeps the rest in order and does not exit' do
    stances = { 'Small Edged' => ['Shield Usage', 'Dodge', 'Evasion'] }

    game_state = nil
    expect { game_state = game_state_with_stances(stances) }.not_to raise_error

    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Small Edged": ignoring "Dodge", not a stance name (valid names: Evasion, Shield Usage, Parry Ability)'
    )
    expect(game_state.stances).to eq('Small Edged' => ['Shield Usage', 'Evasion', 'Parry Ability'])
  end

  it "matches stance names in any case, keeping the user's order, and says to rename the miscased and old ones" do
    game_state = game_state_with_stances('Small Edged' => ['Shield Usage', 'Parry', 'evasion'], 'Bow' => ['parry ability', 'SHIELD USAGE'])

    expect(game_state.stances).to eq('Small Edged' => ['Shield Usage', 'Parry Ability', 'Evasion'],
                                     'Bow'         => ['Parry Ability', 'Shield Usage', 'Evasion'])
    expect(DRC).to have_received(:message).twice
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Small Edged" uses old or miscased names "Parry", "evasion"; rename them to Evasion, Shield Usage, Parry Ability'
    )
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Bow" uses old or miscased names "parry ability", "SHIELD USAGE"; rename them to Evasion, Shield Usage, Parry Ability'
    )
  end

  it "leaves the settings' stances hash and lists as they were" do
    stances = { 'Small Edged' => ['Parry', 'evasion'], 'Bow' => ['Parry Ability'] }
    small_edged_list = stances['Small Edged']

    game_state = game_state_with_stances(stances)

    expect(stances).to eq('Small Edged' => ['Parry', 'evasion'], 'Bow' => ['Parry Ability'])
    expect(stances['Small Edged']).to equal(small_edged_list)
    expect(game_state.stances).not_to equal(stances)
  end

  it 'falls back to Evasion, Shield Usage, Parry Ability when every entry is bad' do
    game_state = game_state_with_stances('Bow' => %w[Dodge Block])

    expect(game_state.stances).to eq('Bow' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Bow": ignoring "Dodge", not a stance name (valid names: Evasion, Shield Usage, Parry Ability)'
    )
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Bow": ignoring "Block", not a stance name (valid names: Evasion, Shield Usage, Parry Ability)'
    )
  end

  it 'drops a repeated stance with a warning instead of exiting' do
    game_state = game_state_with_stances('Bow' => ['Parry Ability', 'Evasion', 'Parry Ability'])

    expect(game_state.stances).to eq('Bow' => ['Parry Ability', 'Evasion', 'Shield Usage'])
    expect(DRC).to have_received(:message).with('*** combat-trainer: stances: "Bow": ignoring the repeated "Parry Ability"')
  end

  it 'maps the old lowercase names, says to rename them, and counts an old name and its new name as a repeat' do
    game_state = game_state_with_stances('Small Edged' => ['parry', 'shield', 'Parry Ability'])

    expect(game_state.stances).to eq('Small Edged' => ['Parry Ability', 'Shield Usage', 'Evasion'])
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: "Small Edged" uses old or miscased names "parry", "shield"; rename them to Evasion, Shield Usage, Parry Ability'
    )
    expect(DRC).to have_received(:message).with('*** combat-trainer: stances: "Small Edged": ignoring the repeated "Parry Ability"')
  end

  it 'reads a single stance name given instead of a list as a one-entry list' do
    game_state = game_state_with_stances('Crossbow' => 'Shield Usage')

    expect(game_state.stances).to eq('Crossbow' => ['Shield Usage', 'Evasion', 'Parry Ability'])
  end

  it 'gives an empty entry (a skill key with no list) the default order without a warning' do
    game_state = game_state_with_stances('Slings' => nil)

    expect(game_state.stances).to eq('Slings' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).not_to have_received(:message)
  end

  it 'completes a short valid list in the default order and keeps a full valid list, without a warning' do
    game_state = game_state_with_stances('Bow' => ['Parry Ability'], 'Offhand Weapon' => ['Shield Usage', 'Parry Ability', 'Evasion'])

    expect(game_state.stances).to eq('Bow'            => ['Parry Ability', 'Evasion', 'Shield Usage'],
                                     'Offhand Weapon' => ['Shield Usage', 'Parry Ability', 'Evasion'])
    expect(DRC).not_to have_received(:message)
  end

  [['Evasion', 'Parry Ability'], 'Evasion'].each do |stances|
    it "ignores a stances setting that is a #{stances.class}, not a hash, with one warning naming its class" do
      game_state = game_state_with_stances(stances)

      expect(game_state.stances).to eq({})
      expect(DRC).to have_received(:message).once
      expect(DRC).to have_received(:message).with(
        "*** combat-trainer: stances: expected weapon skill => list of stance names, got #{stances.class}; ignoring it"
      )
    end
  end

  it 'treats an empty stances setting (nil) as no setting, without a warning' do
    game_state = game_state_with_stances(nil)

    expect(game_state.stances).to eq({})
    expect(DRC).not_to have_received(:message)
  end

  it 'drops a hash given as one weapon skill\'s list with a single warning and gives it the default order' do
    game_state = game_state_with_stances('Bow' => { 'Evasion' => 100 })

    expect(game_state.stances).to eq('Bow' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(
      "*** combat-trainer: stances: \"Bow\": ignoring #{{ 'Evasion' => 100 }.inspect}, not a stance name (valid names: Evasion, Shield Usage, Parry Ability)"
    )
  end

  # Written out, not built from the globals, so a skill dropped from the allow-list fails here.
  all_weapon_skills = ['Small Edged', 'Large Edged', 'Twohanded Edged', 'Small Blunt', 'Large Blunt', 'Twohanded Blunt',
                       'Staves', 'Polearms', 'Melee Mastery', 'Heavy Thrown', 'Light Thrown', 'Missile Mastery',
                       'Bow', 'Slings', 'Crossbow', 'Brawling', 'Offhand Weapon', 'Targeted Magic']

  it 'accepts every weapon skill as a key without a warning' do
    stances = all_weapon_skills.to_h { |skill| [skill, ['Parry Ability']] }

    game_state = game_state_with_stances(stances)

    expect(game_state.stances.keys).to eq(all_weapon_skills)
    expect(DRC).not_to have_received(:message)
  end

  it 'warns about a key that is not a weapon skill, naming it and each weapon skill once, and still cleans its list' do
    game_state = game_state_with_stances('Small edged' => ['Evasion'])

    expect(game_state.stances).to eq('Small edged' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(
      "*** combat-trainer: stances: \"Small edged\" is not a weapon skill, so its list is never used (weapon skills: #{all_weapon_skills.join(', ')})"
    )
  end

  it 'names every unknown key in one warning, inspected so a Symbol key shows as one' do
    game_state = game_state_with_stances(:Bow => ['Evasion'], 'Bow' => ['Evasion'], 'Swords' => ['Evasion'])

    expect(game_state.stances).to eq(:Bow     => ['Evasion', 'Shield Usage', 'Parry Ability'],
                                     'Bow'    => ['Evasion', 'Shield Usage', 'Parry Ability'],
                                     'Swords' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(
      "*** combat-trainer: stances: :Bow, \"Swords\" are not weapon skills, so their lists are never used (weapon skills: #{all_weapon_skills.join(', ')})"
    )
  end

  it 'ignores a setting written as stance points with one warning pointing at stance_override' do
    game_state = game_state_with_stances('Parry Ability' => 0, 'Evasion' => 100, 'Shield Usage' => 94)

    expect(game_state.stances).to eq({})
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(
      '*** combat-trainer: stances: this looks like stance points (stance name => number), but stances: takes weapon skill => list of stance names; ' \
      'put stance points in stance_override (stance_override: <evasion> <parry> <shield>); ignoring it'
    )
  end

  it 'does not take a stance-name key with a list value for stance points: it is an unknown weapon skill' do
    game_state = game_state_with_stances('Evasion' => ['Evasion'])

    expect(game_state.stances).to eq('Evasion' => ['Evasion', 'Shield Usage', 'Parry Ability'])
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(a_string_starting_with('*** combat-trainer: stances: "Evasion" is not a weapon skill'))
  end

  it 'does not take an empty hash for stance points' do
    expect(game_state_with_stances({}).stances).to eq({})
    expect(DRC).not_to have_received(:message)
  end

  it "gives current_weapon_stance the cleaned list for the weapon skill in use" do
    game_state = game_state_with_stances('Small Edged' => ['Dodge', 'Shield Usage'])

    game_state.update_weapon_info('Small Edged')

    expect(game_state.current_weapon_stance).to eq(['Shield Usage', 'Evasion', 'Parry Ability'])
  end
end

# ===================================================================
# GameState -- offhand weapon pickers
# The aiming, doublestrike and whirlwind pickers choose an offhand skill
# from their own *_trainables lists. They used to pick skills this hunt does
# not train (not in weapon_training, or suppressed by gain_check), whose
# weapon name is nil; wielding nil wields nothing and EquipmentManager's
# stow_weapon(nil) stows BOTH hands, main weapon included. gain_check also
# deleted the suppressed skill from the settings' own weapon_training hash.
# All three now share one candidate list: skills with a weapon in
# weapon_training (Tactics needs none), minus the offhand suppressions.
# ===================================================================
RSpec.describe GameState, 'offhand weapon pickers' do
  before(:each) do
    ct_setup
    Harness::DRSkill._reset
    allow(DRC).to receive(:message)
  end

  # Every weapon in these hunts is a plain, non-swappable gear item.
  let(:equipment_manager) do
    double('EquipmentManager', item_by_desc: OpenStruct.new(swappable: false), stow_weapon: true, wield_weapon_offhand?: true)
  end

  # The settings Lich hands combat-trainer: profiles/base.yaml with the unset
  # keys filled from base-empty.yaml's empty_values, then the overrides.
  def hunt_settings(**overrides)
    profiles = File.join(__dir__, '..', 'profiles')
    settings = YAML.unsafe_load_file(File.join(profiles, 'base.yaml'))
    YAML.unsafe_load_file(File.join(profiles, 'base-empty.yaml'))['empty_values'].each do |key, value|
      settings[key] = value if settings[key].nil?
    end
    OpenStruct.new(settings.merge(overrides.transform_keys(&:to_s)))
  end

  # A real GameState built by its own initialize from +settings+.
  def offhand_game_state(settings)
    game_state = GameState.allocate
    # initialize reads @aiming_trainables before it assigns it.
    game_state.instance_variable_set(:@aiming_trainables, [])
    game_state.send(:initialize, settings, equipment_manager)
    game_state
  end

  # Trains +skill+ in the main hand with no mindstate gain until gain_check: 1
  # suppresses it ("***STATUS*** Suppressing <skill> due to skill not training").
  def suppress_in_main_hand(game_state, skill)
    game_state.update_weapon_info(skill)
    Harness::DRSkill._set_xp(skill, 5)
    3.times do
      game_state.action_taken
      game_state.skill_done?
    end
  end

  context 'with a whirlwind_trainables skill missing from weapon_training' do
    it 'never picks it for the whirlwind offhand' do
      settings = hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' },
                               whirlwind_trainables: ['Small Edged', 'Small Blunt', 'Large Blunt'])
      game_state = offhand_game_state(settings)
      game_state.update_weapon_info('Small Edged')
      Harness::DRSkill._set_xp('Large Blunt', 0)
      Harness::DRSkill._set_xp('Small Blunt', 10)

      pick = game_state.determine_whirlwind_weapon_skill

      expect(pick).to eq('Small Blunt')
    end

    it 'picks nothing when it is the only other whirlwind skill' do
      settings = hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Light Thrown' => 'dart' },
                               whirlwind_trainables: ['Small Edged', 'Large Blunt'])
      game_state = offhand_game_state(settings)
      game_state.update_weapon_info('Small Edged')

      expect(game_state.determine_whirlwind_weapon_skill).to be_nil
    end
  end

  context 'when gain_check has suppressed a skill in the main hand' do
    let(:weapons) { { 'Crossbow' => 'latchbow', 'Small Edged' => 'sword', 'Light Thrown' => 'dart', 'Small Blunt' => 'mace' } }

    it 'says so and drops it from this hunt but leaves the settings hash alone' do
      settings = hunt_settings(weapon_training: weapons, combat_trainer_gain_check: 1)
      game_state = offhand_game_state(settings)

      suppress_in_main_hand(game_state, 'Light Thrown')

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Light Thrown due to skill not training')
      expect(game_state.weapon_training.keys).to eq(['Crossbow', 'Small Edged', 'Small Blunt'])
      expect(settings.weapon_training.keys).to eq(['Crossbow', 'Small Edged', 'Light Thrown', 'Small Blunt'])
    end

    it 'does not aim with it in the offhand when offhand gain check is off' do
      settings = hunt_settings(weapon_training: weapons, combat_trainer_gain_check: 1, combat_trainer_offhand_gain_check: 0,
                               aiming_trainables: ['Small Edged', 'Light Thrown'], using_light_crossbow: true)
      game_state = offhand_game_state(settings)
      suppress_in_main_hand(game_state, 'Light Thrown')
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Light Thrown', 0)
      Harness::DRSkill._set_xp('Small Edged', 30)

      pick = game_state.determine_aiming_skill

      expect(pick).to eq('Small Edged')
    end

    it 'does not pick it for a doublestrike' do
      settings = hunt_settings(weapon_training: weapons.merge('Large Edged' => 'broadsword'), combat_trainer_gain_check: 1,
                               doublestrike_trainables: ['Small Edged', 'Small Blunt', 'Large Edged'])
      game_state = offhand_game_state(settings)
      suppress_in_main_hand(game_state, 'Small Blunt')
      game_state.update_weapon_info('Small Edged')
      Harness::DRSkill._set_xp('Small Blunt', 0)
      Harness::DRSkill._set_xp('Large Edged', 20)

      pick = game_state.determine_doublestrike_skill

      expect(pick).to eq('Large Edged')
    end

    it 'does not pick it for the whirlwind offhand' do
      settings = hunt_settings(weapon_training: weapons.merge('Large Edged' => 'broadsword'), combat_trainer_gain_check: 1,
                               whirlwind_trainables: ['Small Edged', 'Small Blunt', 'Large Edged'])
      game_state = offhand_game_state(settings)
      suppress_in_main_hand(game_state, 'Small Blunt')
      game_state.update_weapon_info('Small Edged')
      Harness::DRSkill._set_xp('Small Blunt', 0)
      Harness::DRSkill._set_xp('Large Edged', 20)

      pick = game_state.determine_whirlwind_weapon_skill

      expect(pick).to eq('Large Edged')
    end

    it 'does not aim with Tactics in the offhand once it is suppressed in the main hand' do
      # Tactics needs no weapon, so the offhand pickers offer it whether or not
      # it is in weapon_training; only the offhand blacklist keeps it out.
      settings = hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'sword', 'Tactics' => '' },
                               combat_trainer_gain_check: 1, aiming_trainables: ['Small Edged', 'Tactics'],
                               using_light_crossbow: true)
      game_state = offhand_game_state(settings)
      suppress_in_main_hand(game_state, 'Tactics')
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Tactics', 0)
      Harness::DRSkill._set_xp('Small Edged', 30)

      pick = game_state.determine_aiming_skill

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Tactics due to skill not training')
      expect(pick).to eq('Small Edged')
    end

    it 'does not stow both hands when told to sheath it from the offhand' do
      settings = hunt_settings(weapon_training: weapons, combat_trainer_gain_check: 1)
      game_state = offhand_game_state(settings)
      suppress_in_main_hand(game_state, 'Light Thrown')

      game_state.sheath_offhand_weapon('Light Thrown')

      expect(equipment_manager).not_to have_received(:stow_weapon)
    end
  end

  context 'when the offhand gain check has suppressed a skill in the offhand' do
    it 'does not pick it for a doublestrike either' do
      weapons = { 'Crossbow' => 'latchbow', 'Small Edged' => 'sword', 'Small Blunt' => 'mace', 'Large Edged' => 'broadsword' }
      settings = hunt_settings(weapon_training: weapons, aiming_trainables: ['Small Blunt'], using_light_crossbow: true,
                               doublestrike_trainables: ['Small Edged', 'Small Blunt', 'Large Edged'],
                               combat_trainer_offhand_gain_check: 1)
      game_state = offhand_game_state(settings)
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Small Blunt', 5)
      game_state.offhand_last_exp = 5
      game_state.last_offhand_skill = 'Small Blunt'
      2.times { game_state.determine_aiming_skill }
      game_state.update_weapon_info('Small Edged')
      Harness::DRSkill._set_xp('Large Edged', 20)

      pick = game_state.determine_doublestrike_skill

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Small Blunt in offhand due to skill not training')
      expect(pick).to eq('Large Edged')
    end
  end

  context 'with Tactics in aiming_trainables' do
    it 'still picks Tactics, which needs no weapon in weapon_training' do
      settings = hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'sword' },
                               aiming_trainables: ['Small Edged', 'Tactics'], using_light_crossbow: true)
      game_state = offhand_game_state(settings)
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Tactics', 0)
      Harness::DRSkill._set_xp('Small Edged', 20)

      expect(game_state.determine_aiming_skill).to eq('Tactics')
    end

    it 'stops picking Tactics once offhand gain check suppresses it' do
      settings = hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'sword' },
                               aiming_trainables: ['Small Edged', 'Tactics'], using_light_crossbow: true,
                               combat_trainer_offhand_gain_check: 1)
      game_state = offhand_game_state(settings)
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Tactics', 0)
      Harness::DRSkill._set_xp('Small Edged', 20)
      game_state.offhand_last_exp = 0
      game_state.last_offhand_skill = 'Tactics'
      game_state.determine_aiming_skill

      pick = game_state.determine_aiming_skill

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Tactics in offhand due to skill not training')
      expect(pick).to eq('Small Edged')
    end
  end

  describe '#sheath_offhand_weapon' do
    it 'stows the weapon weapon_training names for the skill' do
      game_state = offhand_game_state(hunt_settings(weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'sword' }))

      game_state.sheath_offhand_weapon('Small Edged')

      expect(equipment_manager).to have_received(:stow_weapon).with('sword')
    end

    it 'stows nothing for a skill with no weapon in weapon_training' do
      game_state = offhand_game_state(hunt_settings(weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'sword' }))

      game_state.sheath_offhand_weapon('Large Blunt')

      expect(equipment_manager).not_to have_received(:stow_weapon)
    end
  end

  describe '#sheath_whirlwind_offhand' do
    it 'stows the whirlwind offhand weapon from the left hand' do
      game_state = offhand_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' }))
      game_state.currently_whirlwinding = true
      game_state.update_whirlwind_weapon_info('Small Blunt')
      $left_hand = 'mace'

      game_state.sheath_whirlwind_offhand

      expect(equipment_manager).to have_received(:stow_weapon).with('mace')
    end

    it 'stows nothing when the whirlwind offhand skill has no weapon in weapon_training' do
      game_state = offhand_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' }))
      game_state.currently_whirlwinding = true
      game_state.update_whirlwind_weapon_info('Large Blunt')
      $left_hand = 'mace'

      game_state.sheath_whirlwind_offhand

      expect(equipment_manager).not_to have_received(:stow_weapon)
    end
  end
end

# ===================================================================
# GameState -- list settings left unset, and spent queues
# damaris_weapon_sets, backstab and ambush_stun_weapons had no empty
# default, so they reached GameState as nil for almost everyone. initialize,
# every wield (the Damaris check), the three offhand pickers, backstab?,
# ambush_stun_training?, the end of every cambrinth charge, and an aim filler
# list that ran out before the shot all called a method on nil. They only
# worked because Lich's NilClass patch answers nil to any method; this suite
# runs without that patch, as plain Ruby does.
# ===================================================================
RSpec.describe GameState, 'with list settings left unset' do
  before(:each) do
    ct_setup
    Harness::DRSkill._reset
    allow(DRC).to receive(:message)
  end

  # The weapons in these hunts are plain, non-swappable gear items.
  let(:equipment_manager) do
    double('EquipmentManager', item_by_desc: OpenStruct.new(swappable: false, short_name: 'mace', container: 'pack'),
                               stow_weapon: true, wield_weapon_offhand?: true)
  end

  # The settings Lich hands combat-trainer: profiles/base.yaml with the unset
  # keys filled from base-empty.yaml's empty_values, then the overrides.
  def lich_settings(**overrides)
    profiles = File.join(__dir__, '..', 'profiles')
    settings = YAML.unsafe_load_file(File.join(profiles, 'base.yaml'))
    YAML.unsafe_load_file(File.join(profiles, 'base-empty.yaml'))['empty_values'].each do |key, value|
      settings[key] = value if settings[key].nil?
    end
    OpenStruct.new(settings.merge(overrides.transform_keys(&:to_s)))
  end

  # A real GameState built by its own initialize from +settings+; #echoed
  # lists what it echoed.
  def build_game_state(settings)
    @echoed = []
    game_state = GameState.allocate
    allow(game_state).to receive(:echo) { |text| @echoed << text }
    # initialize reads @aiming_trainables before it assigns it.
    game_state.instance_variable_set(:@aiming_trainables, [])
    game_state.send(:initialize, settings, equipment_manager)
    game_state
  end

  attr_reader :echoed

  it 'gets an empty Damaris set, backstab list and ambush stun list from Lich when the profile sets none' do
    settings = lich_settings

    expect(settings.damaris_weapon_sets).to eq({})
    expect(settings.backstab).to eq([])
    expect(settings.ambush_stun_weapons).to eq([])
  end

  context 'with no Damaris weapons' do
    it 'builds, and does not announce a Damaris weapon check, from the shipped defaults' do
      game_state = nil

      expect { game_state = build_game_state(lich_settings) }.not_to raise_error

      expect(game_state).to be_a(GameState)
      expect(echoed).not_to include('Identifying the current state of your Damaris weapons...')
    end

    it 'builds, and does not announce a Damaris weapon check, when damaris_weapon_sets reaches it as nil' do
      expect { build_game_state(lich_settings(damaris_weapon_sets: nil)) }.not_to raise_error

      expect(echoed).not_to include('Identifying the current state of your Damaris weapons...')
    end

    it 'says a sword is not a Damaris weapon, with nothing it can turn into' do
      game_state = build_game_state(lich_settings(damaris_weapon_sets: nil))

      expect(game_state.is_damaris_weapon?('sword')).to be false
      expect(game_state.get_damaris_weapon_group('sword')).to be_nil
      expect(game_state.get_damaris_weapon_options('sword')).to eq([])
    end

    it 'wields a sword through the equipment manager, not as a Damaris weapon' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      game_state = build_game_state(lich_settings(damaris_weapon_sets: nil, weapon_training: { 'Small Edged' => 'sword' }))

      wielded = game_state.wield_weapon('Small Edged', true)

      expect(wielded).to eq('sword')
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'picks an offhand doublestrike weapon for a sword in the main hand' do
      settings = lich_settings(damaris_weapon_sets: nil,
                               weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' },
                               doublestrike_trainables: ['Small Edged', 'Small Blunt'])
      game_state = build_game_state(settings)
      game_state.update_weapon_info('Small Edged')

      expect(game_state.determine_doublestrike_skill).to eq('Small Blunt')
    end
  end

  context 'with a Damaris set configured' do
    let(:damaris_sets) { { 'morning star' => ['steel morning star', 'steel scimitar'] } }

    it 'says a sword outside every set is not a Damaris weapon' do
      game_state = build_game_state(lich_settings(damaris_weapon_sets: damaris_sets))

      expect(game_state.is_damaris_weapon?('sword')).to be false
      expect(game_state.get_damaris_weapon_options('sword')).to eq([])
    end

    it 'finds the group and every form for a weapon listed in it' do
      game_state = build_game_state(lich_settings(damaris_weapon_sets: damaris_sets))

      expect(game_state.is_damaris_weapon?('steel scimitar')).to be true
      expect(game_state.get_damaris_weapon_group('steel scimitar')).to eq('morning star')
      expect(game_state.get_damaris_weapon_options('steel scimitar')).to eq(['steel morning star', 'steel scimitar'])
    end

    it 'announces the Damaris weapon check' do
      allow(DRCI).to receive(:exists?).and_return(true)

      build_game_state(lich_settings(damaris_weapon_sets: damaris_sets))

      expect(echoed).to include('Identifying the current state of your Damaris weapons...')
    end

    it 'builds with a group that lists no forms, and treats that group as holding no weapon' do
      game_state = nil
      sets = { 'empty group' => nil, 'morning star' => ['steel morning star'] }
      allow(DRCI).to receive(:exists?).and_return(true)

      expect { game_state = build_game_state(lich_settings(damaris_weapon_sets: sets)) }.not_to raise_error

      expect(game_state.is_damaris_weapon?('sword')).to be false
      expect(game_state.get_damaris_weapon_state('empty group')).to be_nil
      expect(game_state.get_damaris_weapon_state('morning star')).to eq('steel morning star')
    end
  end

  # damaris_weapon_sets takes group name => list of forms. Before, a list here
  # (a 'damaris_weapon_sets: []' placeholder, or forms with no group name)
  # raised NoMethodError for transform_values and combat-trainer never started.
  context 'with damaris_weapon_sets written as something other than a hash' do
    it 'builds with no Damaris weapons, and says nothing, from an empty list placeholder' do
      game_state = nil

      expect { game_state = build_game_state(lich_settings(damaris_weapon_sets: [])) }.not_to raise_error

      expect(game_state.is_damaris_weapon?('steel scimitar')).to be false
      expect(echoed).not_to include('Identifying the current state of your Damaris weapons...')
      expect(DRC).not_to have_received(:message)
    end

    it 'builds with no Damaris weapons, and says once that the setting is ignored, from a list of forms' do
      game_state = nil

      expect { game_state = build_game_state(lich_settings(damaris_weapon_sets: ['steel scimitar'])) }.not_to raise_error

      expect(game_state.is_damaris_weapon?('steel scimitar')).to be false
      expect(echoed).not_to include('Identifying the current state of your Damaris weapons...')
      expect(DRC).to have_received(:message).once
      expect(DRC).to have_received(:message)
        .with('*** combat-trainer: damaris_weapon_sets: expected weapon => list of forms, got Array; ignoring it')
    end

    it 'builds with no Damaris weapons, and says once that the setting is ignored, from a single name' do
      game_state = nil

      expect { game_state = build_game_state(lich_settings(damaris_weapon_sets: 'foo')) }.not_to raise_error

      expect(game_state.is_damaris_weapon?('foo')).to be false
      expect(DRC).to have_received(:message).once
      expect(DRC).to have_received(:message)
        .with('*** combat-trainer: damaris_weapon_sets: expected weapon => list of forms, got String; ignoring it')
    end

    it 'keeps a correct set unchanged, and says nothing' do
      allow(DRCI).to receive(:exists?).and_return(true)

      game_state = build_game_state(lich_settings(damaris_weapon_sets: { 'morning star' => ['steel morning star', 'steel scimitar'] }))

      expect(game_state.get_damaris_weapon_group('steel scimitar')).to eq('morning star')
      expect(game_state.get_damaris_weapon_options('steel scimitar')).to eq(['steel morning star', 'steel scimitar'])
      expect(DRC).not_to have_received(:message)
    end
  end

  context 'with backstab and ambush_stun_weapons reaching it as nil' do
    it 'neither backstabs nor trains ambush stun with a sword' do
      game_state = build_game_state(lich_settings(backstab: nil, ambush_stun_weapons: nil, backstab_past_mindlock: true,
                                                  weapon_training: { 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Small Edged')

      expect(game_state.backstab?).to be false
      expect(game_state.ambush_stun_training?).to be false
    end
  end

  context 'with backstab written as one weapon skill rather than a list' do
    it 'backstabs with that skill below mindlock' do
      game_state = build_game_state(lich_settings(backstab: 'Small Edged', weapon_training: { 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Small Edged')
      Harness::DRSkill._set_xp('Backstab', 10)

      expect(game_state.backstab?).to be true
    end
  end

  context 'when a cambrinth charge list runs out' do
    before do
      allow(DRStats).to receive(:trader?).and_return(false)
      allow(DRCA).to receive(:charge?).and_return(true)
      allow(DRCA).to receive(:harness_mana)
    end

    it 'charges once, then reports charging done and stays done' do
      game_state = build_game_state(lich_settings)
      game_state.cambrinth_charges([5])

      expect(game_state.check_charging?).to be true
      expect(game_state.check_charging?).to be false
      expect(game_state.check_charging?).to be false
    end

    it 'harnesses once, then has nothing left to harness' do
      game_state = build_game_state(lich_settings)
      game_state.cambrinth_charges([5])

      game_state.check_harness
      game_state.check_harness
      game_state.check_harness

      expect(DRCA).to have_received(:harness_mana).once.with([5])
    end

    it 'clears the charges when handed nil' do
      game_state = build_game_state(lich_settings)
      game_state.cambrinth_charges([[5, 5]])

      game_state.cambrinth_charges(nil)

      expect(game_state.check_charging?).to be false
    end
  end

  context 'with no aim fillers for the weapon skill in use' do
    it 'starts an empty aim queue: done aiming, nothing to do' do
      game_state = build_game_state(lich_settings(aim_fillers: { 'Bow' => ['appraise'] },
                                                  weapon_training: { 'Slings' => 'sling' }))
      game_state.update_weapon_info('Slings')

      game_state.set_aim_queue

      expect(game_state.done_aiming?).to be true
      expect(game_state.next_aim_action).to be_nil
    end
  end
end

# ===================================================================
# A weapon that cannot be wielded (#8344)
# The GameState wield helpers dropped EquipmentManager's answer and always
# returned the configured weapon name, so a failed wield looked like a
# success. A Barbarian whose yaml named a morning star he did not carry moved
# to Large Blunt with empty hands:
#   [combat-trainer]>get my morning.star
#   EquipmentManager: Could not find morning.star anywhere
# check_weapon still turned whirlwind on, and every 'whirlwind' drew
#   With your fist?  That might hurt.
# and a 15 s timeout. A failed wield now returns nil, check_weapon only
# whirlwinds with the main weapon in hand, and the callers that use the
# returned name cope with nil.
# ===================================================================
RSpec.describe "combat-trainer when a weapon cannot be wielded" do
  before(:each) do
    ct_setup
    Harness::DRSkill._reset
    allow(DRC).to receive(:message)
  end

  # Plain, non-swappable gear items. Each example says whether the wield works.
  let(:equipment_manager) do
    double('EquipmentManager', item_by_desc: OpenStruct.new(swappable: false, short_name: 'morning star', container: 'pack'),
                               stow_weapon: true, turn_to_weapon?: true)
  end

  # The settings Lich hands combat-trainer: profiles/base.yaml with the unset
  # keys filled from base-empty.yaml's empty_values, then the overrides.
  def hunt_settings(**overrides)
    profiles = File.join(__dir__, '..', 'profiles')
    settings = YAML.unsafe_load_file(File.join(profiles, 'base.yaml'))
    YAML.unsafe_load_file(File.join(profiles, 'base-empty.yaml'))['empty_values'].each do |key, value|
      settings[key] = value if settings[key].nil?
    end
    OpenStruct.new(settings.merge(overrides.transform_keys(&:to_s)))
  end

  # A real GameState built by its own initialize from +settings+.
  def real_game_state(settings)
    game_state = GameState.allocate
    # initialize reads @aiming_trainables before it assigns it.
    game_state.instance_variable_set(:@aiming_trainables, [])
    game_state.send(:initialize, settings, equipment_manager)
    game_state
  end

  describe "GameState#wield_weapon" do
    it 'returns nil when the equipment manager cannot find the main weapon' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star' }))

      wielded = game_state.wield_weapon('Large Blunt', true)

      expect(wielded).to be_nil
      expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt')
    end
  end

  describe "GameState#wield_offhand_weapon" do
    it 'returns nil when the offhand wield fails' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Blunt' => 'mace' }))

      expect(game_state.wield_offhand_weapon('Small Blunt')).to be_nil
    end

    it 'returns the weapon name when the offhand wield works' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Blunt' => 'mace' }))

      expect(game_state.wield_offhand_weapon('Small Blunt')).to eq('mace')
    end
  end

  context "with a Damaris weapon (GameState#wield_weapon)" do
    let(:damaris_sets) { { 'morning star' => ['steel morning star', 'steel scimitar'] } }

    it 'returns nil, turns nothing and keeps the known form when the weapon cannot be got' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = real_game_state(hunt_settings(damaris_weapon_sets: damaris_sets,
                                                 weapon_training: { 'Large Edged' => 'steel scimitar' }))

      wielded = game_state.wield_weapon('Large Edged', true)

      expect(wielded).to be_nil
      expect(equipment_manager).not_to have_received(:turn_to_weapon?)
      expect(game_state.get_damaris_weapon_state('morning star')).to eq('steel morning star')
    end

    it 'turns it and returns the new form when the wield works' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      game_state = real_game_state(hunt_settings(damaris_weapon_sets: damaris_sets,
                                                 weapon_training: { 'Large Edged' => 'steel scimitar' }))

      wielded = game_state.wield_weapon('Large Edged', true)

      expect(wielded).to eq('steel scimitar')
      expect(equipment_manager).to have_received(:turn_to_weapon?).with('star', 'scimitar')
    end
  end

  describe "GameState#wield_whirlwind_offhand" do
    def whirlwinding_with_mace_offhand
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' }))
      game_state.update_weapon_info('Small Edged')
      game_state.currently_whirlwinding = true
      game_state.update_whirlwind_weapon_info('Small Blunt')
      game_state
    end

    it 'returns nil when the whirlwind offhand cannot be wielded' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)

      expect(whirlwinding_with_mace_offhand.wield_whirlwind_offhand).to be_nil
    end

    it 'returns the offhand name when it is wielded' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)

      expect(whirlwinding_with_mace_offhand.wield_whirlwind_offhand).to eq('mace')
    end
  end

  describe 'SetupProcess#check_weapon' do
    let(:barbarian_settings) do
      hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'morning star', 'Small Blunt' => 'mace' },
                    whirlwind_trainables: ['Small Edged', 'Large Blunt', 'Small Blunt'])
    end

    def setup_process
      setup = SetupProcess.allocate
      setup.instance_variable_set(:@equipment_manager, equipment_manager)
      setup.instance_variable_set(:@firing_check, 0)
      setup
    end

    it 'does not turn whirlwind on when the Large Blunt weapon cannot be wielded' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
      game_state = real_game_state(barbarian_settings)
      game_state.update_weapon_info('Large Blunt')

      setup_process.send(:check_weapon, game_state)

      expect(game_state.currently_whirlwinding).to be false
      expect(equipment_manager).not_to have_received(:wield_weapon_offhand?)
    end

    it 'turns whirlwind off when it was on for the last weapon and the next one cannot be wielded' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
      game_state = real_game_state(barbarian_settings)
      game_state.update_weapon_info('Small Edged')
      game_state.currently_whirlwinding = true
      game_state.update_weapon_info('Large Blunt')

      setup_process.send(:check_weapon, game_state)

      expect(game_state.currently_whirlwinding).to be false
    end

    it 'turns whirlwind on and wields the offhand when the Large Blunt weapon is in hand' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
      Harness::DRSkill._set_xp('Small Edged', 30)
      Harness::DRSkill._set_xp('Small Blunt', 0)
      game_state = real_game_state(barbarian_settings)
      game_state.update_weapon_info('Large Blunt')

      setup_process.send(:check_weapon, game_state)

      expect(game_state.currently_whirlwinding).to be true
      expect(equipment_manager).to have_received(:wield_weapon_offhand?).with('mace')
    end
  end

  # The hands as the game shows them, for the examples that check what is put
  # away: each weapon is a gear item matched by its own name, a wield that
  # works puts it in the right hand, putting it away empties that hand, and
  # DRCI.in_hands? reads the hands. +wields+ is what every wield answers.
  def track_hands(wields: true)
    allow(equipment_manager).to receive(:item_by_desc) do |desc|
      OpenStruct.new(swappable: false, short_name: desc, container: 'pack', short_regex: /\b#{Regexp.escape(desc.to_s)}/i)
    end
    allow(equipment_manager).to receive(:wield_weapon?) do |desc, _skill|
      $right_hand = "steel #{desc}" if wields
      wields
    end
    allow(equipment_manager).to receive(:stow_weapon) do |desc|
      $right_hand = nil if desc && $right_hand =~ /\b#{Regexp.escape(desc)}/i
      true
    end
    allow(DRCI).to receive(:in_hands?) do |item|
      regex = item.is_a?(String) ? /\b#{Regexp.escape(item)}/i : item.short_regex
      [$left_hand, $right_hand].compact.any? { |held| held =~ regex }
    end
  end

  # On a change of weapon skill, check_weapon puts the last skill's weapon
  # away. EquipmentManager#stow_weapon(nil) stows whatever is in both hands, so
  # a last skill with no weapon name must put nothing away, and a last skill
  # that has left weapon_training (gain_check, or a weapon that cannot be
  # wielded) is put away by the weapon its yaml names. stow_weapon(name) sends
  # its command whether or not the weapon is held, so a weapon that is not in
  # hand is not put away.
  describe 'SetupProcess#check_weapon putting the last weapon away' do
    def setup_process
      setup = SetupProcess.allocate
      setup.instance_variable_set(:@equipment_manager, equipment_manager)
      setup.instance_variable_set(:@firing_check, 0)
      setup
    end

    before(:each) { track_hands }

    it 'puts nothing away on the first pick, when no skill was trained before' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star' }))
      game_state.update_weapon_info('Large Blunt')

      setup_process.send(:check_weapon, game_state)

      expect(equipment_manager).not_to have_received(:stow_weapon)
      expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt')
    end

    it 'puts the morning star away by name when gain_check suppressed Large Blunt while it was in hand' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state) # the morning star is wielded
      game_state.send(:suppress_weapon_skill, 'Large Blunt')
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:stow_weapon).with('morning star').once
      expect(equipment_manager).not_to have_received(:stow_weapon).with(nil)
    end

    it 'puts nothing away when the last skill has no weapon in weapon_training (nil)' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Brawling' => nil, 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Brawling')
      setup = setup_process
      setup.send(:check_weapon, game_state)
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).not_to have_received(:stow_weapon)
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'puts nothing away when the last skill has an empty weapon in weapon_training' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Brawling' => '', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Brawling')
      setup = setup_process
      setup.send(:check_weapon, game_state)
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).not_to have_received(:stow_weapon)
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'still puts an ordinary last weapon away by name' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state)
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:stow_weapon).with('morning star').once
    end

    it 'puts nothing away when the longbow of a skill dropped after two failed wields is not in hand' do
      track_hands(wields: false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Bow')
      setup = setup_process
      2.times { setup.send(:check_weapon, game_state) } # the longbow fails twice: Bow is dropped
      track_hands
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(game_state.weapon_training.keys).to eq(['Small Edged'])
      expect(equipment_manager).not_to have_received(:stow_weapon)
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'puts the longbow away by name when its skill was dropped but the longbow is in hand after all' do
      track_hands(wields: false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Bow')
      setup = setup_process
      2.times { setup.send(:check_weapon, game_state) } # both wields report a failure: Bow is dropped
      $right_hand = 'yew longbow' # the second wield's reply was missed, but the longbow came out
      track_hands
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:stow_weapon).with('longbow').once
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'puts nothing away when the last weapon is not in the gear list' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'sword' }))
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state) # the morning star is wielded
      allow(equipment_manager).to receive(:item_by_desc).and_return(nil)
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).not_to have_received(:stow_weapon)
    end

    it 'puts the morning star away once, then nothing when a summoned weapon comes up after the weapon skill was cleared' do
      allow(DRStats).to receive(:moon_mage?).and_return(true)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'moonblade' },
                                                 summoned_weapons: [{ 'name' => 'Small Edged' }]))
      allow(game_state).to receive(:prepare_summoned_weapon)
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state) # the morning star is wielded
      game_state.send(:suppress_weapon_skill, 'Large Blunt')
      game_state.update_weapon_info(nil)
      setup.send(:check_weapon, game_state) # nothing to train: the morning star goes away
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:stow_weapon).once
      expect(equipment_manager).to have_received(:stow_weapon).with('morning star')
      expect(game_state).to have_received(:prepare_summoned_weapon).with(nil)
    end

    it 'breaks a summoned hammer by name when gain_check suppressed its skill while it was out' do
      allow(DRStats).to receive(:moon_mage?).and_return(false)
      allow(DRCS).to receive(:break_summoned_weapon)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'hammer', 'Small Edged' => 'sword' },
                                                 summoned_weapons: [{ 'name' => 'Large Blunt' }]))
      allow(game_state).to receive(:prepare_summoned_weapon)
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state) # the hammer is summoned
      game_state.send(:suppress_weapon_skill, 'Large Blunt')
      game_state.update_weapon_info('Small Edged')

      setup.send(:check_weapon, game_state)

      expect(DRCS).to have_received(:break_summoned_weapon).with('hammer')
      expect(equipment_manager).not_to have_received(:stow_weapon)
    end
  end

  describe 'AttackProcess' do
    def attack_process(**ivars)
      ap = AttackProcess.allocate
      { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0, use_overrides_for_aiming_trainables: false }
        .merge(ivars).each { |k, v| ap.instance_variable_set(:"@#{k}", v) }
      allow(ap).to receive(:waitrt?)
      ap
    end

    it 'puts nothing away after a doublestrike when the offhand weapon could not be wielded' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' },
                                                 doublestrike_trainables: ['Small Edged', 'Small Blunt']))
      game_state.update_weapon_info('Small Edged')
      allow(game_state).to receive(:use_charged_maneuver).with('doublestrike').and_return(true)

      attack_process.send(:attack_melee, 'doublestrike', game_state)

      expect(equipment_manager).to have_received(:wield_weapon_offhand?).with('mace', 'Small Blunt')
      expect(equipment_manager).not_to have_received(:stow_weapon)
    end

    # wield_weapon_offhand? also fails after a GET that worked, when the swap to the
    # left hand fails: the mace is then in a hand and must not stay there.
    it 'puts the mace away after a doublestrike when its wield failed but a hand holds it' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      allow(DRCI).to receive(:in_hands?).and_return(true)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Small Blunt' => 'mace' },
                                                 doublestrike_trainables: ['Small Edged', 'Small Blunt']))
      game_state.update_weapon_info('Small Edged')
      allow(game_state).to receive(:use_charged_maneuver).with('doublestrike').and_return(true)

      attack_process.send(:attack_melee, 'doublestrike', game_state)

      expect(equipment_manager).to have_received(:stow_weapon).with('mace').once
    end

    it 'neither throws nor tries to pick up a thrown aiming trainable that could not be wielded' do
      Flags.add('ct-aim-failed', 'stop aiming')
      Flags.add('ct-ranged-ready', 'best shot')
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => 'dart' },
                                                 aiming_trainables: ['Light Thrown'], using_light_crossbow: true,
                                                 attack_overrides: { 'Light Thrown' => 'throw' }))
      game_state.update_weapon_info('Crossbow')
      game_state.loaded = true
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }

      attack_process(use_overrides_for_aiming_trainables: true).send(:attack_aimed, nil, game_state)

      expect(sent).to eq([])
    end
  end

  # dr-scripts #8344: with nothing in hand, 'whirlwind' (and a weapon maneuver) draws
  # "With your fist?  That might hurt." and no Roundtime. The melee attack's match list
  # lacked it, so each one waited out the 15 second bput timeout.
  describe 'when an attack draws "With your fist?  That might hurt."' do
    # Logged on a Barbarian whose Large Blunt weapon could not be wielded:
    #   02:55:47  [combat-trainer]>whirlwind
    #   02:55:48  With your fist?  That might hurt.
    #   02:56:02  DRC: No match was found after 15 seconds for command 'whirlwind'
    # The game puts two spaces after the question mark.
    let(:fist) { 'With your fist?  That might hurt.' }

    let(:barbarian_settings) do
      hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Blunt' => 'mace' },
                    whirlwind_trainables: ['Large Blunt', 'Small Blunt'])
    end

    before(:each) do
      $server_buffer = []
      Harness::DRSkill._set_xp('Small Blunt', 0)
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
    end

    after(:each) { $server_buffer = [] }

    include GameLineFeed

    # DRC.bput the way lich-5 runs it (game_reply): '' when the line matches no
    # pattern (a timeout, after 15 seconds in the game). Each answer is kept in
    # +answers+.
    def game_replies(line, answers = [])
      allow(DRC).to receive(:bput) do |_command, *matches|
        (answers << game_reply([line], matches)).last
      end
      answers
    end

    def setup_process
      setup = SetupProcess.allocate
      setup.instance_variable_set(:@equipment_manager, equipment_manager)
      setup.instance_variable_set(:@firing_check, 0)
      setup
    end

    def attack_process
      ap = AttackProcess.allocate
      ap.instance_variable_set(:@hide_type, 'hide')
      allow(ap).to receive(:waitrt?)
      ap
    end

    # A Barbarian on Large Blunt whose morning star the weapon check wielded, so it is
    # whirlwinding, and whose next attack is a whirlwind.
    def whirlwinding_barbarian(setup)
      game_state = real_game_state(barbarian_settings)
      game_state.update_weapon_info('Large Blunt')
      setup.send(:check_weapon, game_state)
      allow(game_state).to receive(:melee_attack_verb).and_return('whirlwind')
      game_state
    end

    {
      'two spaces, as the game sends it' => 'With your fist?  That might hurt.',
      'one space'                        => 'With your fist? That might hurt.'
    }.each do |spacing, reply|
      it "takes the reply as the attack's answer instead of timing out (#{spacing})" do
        allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
        game_state = whirlwinding_barbarian(setup_process)
        answers = game_replies(reply)

        attack_process.send(:attack_melee, nil, game_state)

        expect(answers).to eq([reply.chomp('.')])
        expect(game_state.weapon_out_of_hand?).to be true
      end
    end

    it 'wields the morning star again on the next weapon check and keeps whirlwinding' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt').twice
      expect(game_state.currently_whirlwinding).to be true
      expect(game_state.weapon_out_of_hand?).to be false
    end

    it 'turns whirlwind off on the next weapon check when the morning star cannot be wielded again' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true, false)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      setup.send(:check_weapon, game_state)

      expect(game_state.currently_whirlwinding).to be false
    end

    it 'keeps Large Blunt and ends the tick when the re-wield fails once' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true, false)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      tick_ended = setup.send(:check_weapon, game_state)

      expect(tick_ended).to be true
      expect(game_state.weapon_training.keys).to eq(['Large Blunt', 'Small Blunt'])
      expect(DRC).not_to have_received(:message)
    end

    it 'drops Large Blunt when the morning star cannot be wielded again on the check after that' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true, false)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)
      setup.send(:check_weapon, game_state)

      dropped = setup.send(:check_weapon, game_state)

      expect(dropped).to be true
      expect(game_state.weapon_training.keys).to eq(['Small Blunt'])
      expect(DRC).to have_received(:message)
        .with('*** combat-trainer: Could not wield morning star for Large Blunt. Not training Large Blunt for the rest of this hunt.')
    end

    it 'puts nothing away and keeps the skill on the re-wield' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).not_to have_received(:stow_weapon) # the first check had no last weapon either
      expect(game_state.weapon_skill).to eq('Large Blunt')
    end

    it 'tries the re-wield twice after a failure, then drops the skill and tries no more' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true, false)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      4.times { setup.send(:check_weapon, game_state) }

      expect(equipment_manager).to have_received(:wield_weapon?).exactly(3).times # the first check's, then two re-wields
    end

    it 'tries the re-wield once, not on every later weapon check, when it works' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies(fist)
      attack_process.send(:attack_melee, nil, game_state)

      3.times { setup.send(:check_weapon, game_state) }

      expect(equipment_manager).to have_received(:wield_weapon?).twice
    end

    it 'does not wield again after an ordinary Roundtime' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      setup = setup_process
      game_state = whirlwinding_barbarian(setup)
      game_replies('Roundtime: 5 sec.')
      attack_process.send(:attack_melee, nil, game_state)

      setup.send(:check_weapon, game_state)

      expect(equipment_manager).to have_received(:wield_weapon?).once
      expect(game_state.weapon_out_of_hand?).to be false
    end

    it 'does not take another player saying it for the reply' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      game_state = whirlwinding_barbarian(setup_process)
      answers = game_replies('Kalros says, "With your fist?  That might hurt."')

      attack_process.send(:attack_melee, nil, game_state)

      expect(answers).to eq([''])
      expect(game_state.weapon_out_of_hand?).to be false
    end

    context 'with summoned weapons' do
      # A Warrior Mage training Large Blunt and Small Blunt with summoned weapons. What
      # GameState#prepare_summoned_weapon is asked for is kept in +summons+: false means
      # summon it first, the summoned_weapons entry means it is already out.
      def summoner(summons)
        allow(DRStats).to receive(:moon_mage?).and_return(false)
        allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
        game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'hammer', 'Small Blunt' => 'mace' },
                                                   summoned_weapons: [{ 'name' => 'Large Blunt' }, { 'name' => 'Small Blunt' }]))
        allow(game_state).to receive(:prepare_summoned_weapon) { |already_out| summons << already_out }
        allow(game_state).to receive(:melee_attack_verb).and_return('attack')
        game_state
      end

      it 'summons the weapon again on the next weapon check, and wields nothing' do
        summons = []
        game_state = summoner(summons)
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process
        setup.send(:check_weapon, game_state)
        game_replies(fist)
        attack_process.send(:attack_melee, nil, game_state)

        setup.send(:check_weapon, game_state)

        expect(summons).to eq([nil, false])
        expect(equipment_manager).not_to have_received(:wield_weapon?)
      end

      it 'only shapes the weapon already out on a switch between two summoned skills' do
        summons = []
        game_state = summoner(summons)
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process
        setup.send(:check_weapon, game_state)
        game_state.update_weapon_info('Small Blunt')

        setup.send(:check_weapon, game_state)

        expect(summons).to eq([nil, { 'name' => 'Large Blunt' }])
      end
    end

    context 'with a weapon maneuver (GameState#use_charged_maneuver)' do
      def cleaving_barbarian
        allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
        game_state = whirlwinding_barbarian(setup_process)
        game_state.instance_variable_set(:@charged_maneuvers, { 'Large Blunt' => 'cleave' })
        game_state.instance_variable_set(:@cooldown_timers, { 'cleave' => Time.now - 120 })
        allow(game_state).to receive(:waitrt?)
        game_state
      end

      it 'notes the weapon is out of hand, so the next weapon check wields it again' do
        game_state = cleaving_barbarian
        game_replies(fist)

        game_state.use_charged_maneuver('cleave')

        expect(game_state.weapon_out_of_hand?).to be true
      end

      it 'does not note it for a weapon that is in hand but unsuitable' do
        game_state = cleaving_barbarian
        game_replies('This works best when you use a suitable weapon.')

        game_state.use_charged_maneuver('cleave')

        expect(game_state.weapon_out_of_hand?).to be false
      end
    end
  end

  # dr-scripts #8344: a skill whose weapon could not be wielded stayed in the
  # rotation, so combat-trainer fought bare-handed on it for the whole hunt
  # instead of moving to a skill whose weapon the character has. Once its weapon
  # has failed to wield twice, on consecutive attempts while training that
  # skill, it is now dropped for the rest of the hunt, the way gain_check
  # suppresses a skill that does not train.
  describe 'SetupProcess when the weapon for a weapon skill cannot be wielded' do
    let(:morning_star_dropped) do
      '*** combat-trainer: Could not wield morning star for Large Blunt. Not training Large Blunt for the rest of this hunt.'
    end

    before(:each) do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
    end

    # GameState#initialize adds Brawling to $aim_skills and $ranged_skills for a
    # blowgun (each combat-trainer start sets them afresh); put them back, so a
    # later example does not take Brawling for an aimed skill.
    around(:each) do |example|
      aim_skills = $aim_skills.dup
      ranged_skills = $ranged_skills.dup
      example.run
    ensure
      $aim_skills = aim_skills
      $ranged_skills = ranged_skills
    end

    def setup_process
      setup = SetupProcess.allocate
      { equipment_manager: equipment_manager, firing_check: 0, ignore_weapon_mindstate: false,
        offhand_trainables: false, priority_weapons: [] }.each { |k, v| setup.instance_variable_set(:"@#{k}", v) }
      setup
    end

    # The Barbarian from the issue: every weapon skill capped (34/34), and a
    # hunting yaml naming a morning star he does not carry. Every other weapon
    # wields.
    def capped_barbarian(weapons, **settings)
      weapons.each_key { |skill| Harness::DRSkill._set_xp(skill, 34) }
      allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name != 'morning star' }
      real_game_state(hunt_settings(weapon_training: weapons, **settings))
    end

    # EquipmentManager#wield_weapon? also fails for a moment's reason: a hand
    # too injured, a hand still full after a failed stow, a stun or web, a
    # timeout. One such failure must not cost the skill for the whole hunt, so
    # a skill is dropped only when its weapon fails to wield twice on
    # consecutive attempts while training it.
    context 'when a wield fails once (a hurt or full hand, a stun)' do
      it 'keeps the skill, says nothing and ends the tick on the first failure' do
        game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
        game_state.update_weapon_info('Large Blunt')

        tick_ended = setup_process.send(:check_weapon, game_state)

        expect(tick_ended).to be true
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
        expect(DRC).not_to have_received(:message)
      end

      it 'tries the wield again on the next check and drops the skill, with one message, when that fails too' do
        game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process
        setup.send(:check_weapon, game_state)

        dropped = setup.send(:check_weapon, game_state)
        setup.send(:check_weapon, game_state)

        expect(dropped).to be true
        expect(game_state.weapon_training.keys).to eq(['Small Edged'])
        expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt').twice
        expect(DRC).to have_received(:message).with(morning_star_dropped).once
      end

      it 'keeps the skill after a failure, a wield that works and another failure' do
        game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
        allow(equipment_manager).to receive(:wield_weapon?).and_return(false, true, false)
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process
        setup.send(:check_weapon, game_state) # fails
        setup.send(:check_weapon, game_state) # works
        game_state.weapon_out_of_hand!        # "With your fist?" on a later attack

        tick_ended = setup.send(:check_weapon, game_state) # fails

        expect(tick_ended).to be true
        expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt').exactly(3).times
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
        expect(DRC).not_to have_received(:message)
      end

      it 'keeps both skills when two different skills each fail once' do
        game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star', 'Small Blunt' => 'mace' })
        attempts = Hash.new(0)
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| (attempts[name] += 1) > 1 }
        setup = setup_process
        game_state.update_weapon_info('Large Blunt')
        setup.send(:check_weapon, game_state)
        game_state.update_weapon_info('Small Edged')

        setup.send(:check_weapon, game_state)

        expect(attempts).to eq('morning star' => 1, 'sword' => 1)
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt', 'Small Blunt'])
        expect(DRC).not_to have_received(:message)
      end

      it 'ends the tick and keeps the skill in SetupProcess#execute' do
        game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process
        { stance_override: nil, override_done: true, cycle_regalia: nil, cycle_armors: {},
          armor_hysteresis: false, cycle_armors_time: 0, last_cycle_time: Time.now }
          .each { |k, v| setup.instance_variable_set(:"@#{k}", v) }
        allow(setup).to receive(:waitrt?)
        allow(setup).to receive(:determine_next_to_train)
        allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin'])

        expect(setup.execute(game_state)).to be true
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
        expect(DRC).not_to have_received(:message)
      end
    end

    # Failed wields count only on consecutive attempts while training that
    # skill: moving to another skill after the weapon was in hand starts the
    # count again, so two moment's failures an hour apart do not drop it. A
    # skill whose weapon has not been in hand since training moved to it keeps
    # its count, so a weapon that is not carried is still dropped however the
    # skills alternate.
    context 'when training moves to another skill between failed wields' do
      # One SetupProcess tick in a room with two goblins (not dancing, not
      # retreating), stance left alone and no armor to swap.
      def goblin_tick_process
        setup = setup_process
        { stance_override: nil, override_done: true, cycle_regalia: nil, cycle_armors: {},
          armor_hysteresis: false, cycle_armors_time: 0, last_cycle_time: Time.now }
          .each { |k, v| setup.instance_variable_set(:"@#{k}", v) }
        allow(setup).to receive(:waitrt?)
        allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin'])
        setup
      end

      it 'keeps Small Edged after a failed re-wield, a turn on Large Blunt and one more failure' do
        sword_answers = [true, false, false] # wields; fails after a fist reply; fails on the way back
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name == 'mace' || sword_answers.shift }
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'mace' }))
        setup = setup_process
        game_state.update_weapon_info('Small Edged')
        setup.send(:check_weapon, game_state) # the sword is wielded
        game_state.weapon_out_of_hand!        # "With your fist?" on a later attack
        setup.send(:check_weapon, game_state) # the sword fails once
        game_state.update_weapon_info('Large Blunt')
        setup.send(:check_weapon, game_state) # the mace is wielded
        game_state.update_weapon_info('Small Edged')

        tick_ended = setup.send(:check_weapon, game_state) # the sword fails once more

        expect(tick_ended).to be true
        expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged').exactly(3).times
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
        expect(DRC).not_to have_received(:message)
      end

      it 'drops a sword that is not carried when it fails, the retry on the next tick fails too, with one message' do
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name == 'mace' }
        Harness::DRSkill._set_xp('Small Edged', 0)
        Harness::DRSkill._set_xp('Large Blunt', 10)
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'mace' }))
        setup = goblin_tick_process

        ticks = Array.new(3) { setup.execute(game_state) } # picks Small Edged, retries it, moves on

        expect(ticks).to eq([true, true, false])
        expect(game_state.weapon_training.keys).to eq(['Large Blunt'])
        expect(game_state.weapon_skill).to eq('Large Blunt')
        expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged').twice
        expect(DRC).to have_received(:message)
          .with('*** combat-trainer: Could not wield sword for Small Edged. Not training Small Edged for the rest of this hunt.').once
      end

      # A capped Small Edged (34/34) in a two-skill rotation is picked each time
      # Large Blunt is done and is done again on the very next tick, so training
      # moves off it before the retry of its failed wield. Clearing its count
      # there would cost one empty-handed tick per Large Blunt turn all hunt.
      it 'drops a capped skill whose weapon is not carried though training moves off it before every retry' do
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name == 'mace' }
        Harness::DRSkill._set_xp('Small Edged', 34)
        Harness::DRSkill._set_xp('Large Blunt', 0)
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'mace' }))
        setup = goblin_tick_process
        setup.execute(game_state) # picks Large Blunt and wields the mace
        game_state.action_taken(10) # Large Blunt is done (combat_trainer_action_count 10)
        setup.execute(game_state) # picks Small Edged: the sword fails once
        setup.execute(game_state) # Small Edged (34) is done: back to Large Blunt
        game_state.action_taken(10)

        tick_ended = setup.execute(game_state) # picks Small Edged: the sword fails again

        expect(tick_ended).to be true
        expect(game_state.weapon_training.keys).to eq(['Large Blunt'])
        expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged').twice
        expect(DRC).to have_received(:message)
          .with('*** combat-trainer: Could not wield sword for Small Edged. Not training Small Edged for the rest of this hunt.').once
      end

      it 'keeps the failed wields of a dropped skill when training moves on, so a dance on it does not put it back' do
        scimitar_answers = [true, false, false] # wields; then fails twice after a fist reply
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name == 'mace' || scimitar_answers.shift }
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'mace' },
                                                   dance_skill: 'Small Edged', dynamic_dance_skill: false))
        setup = setup_process
        game_state.update_weapon_info('Small Edged')
        setup.send(:check_weapon, game_state) # the scimitar is wielded
        game_state.weapon_out_of_hand!        # "With your fist?" on a later attack
        2.times { setup.send(:check_weapon, game_state) } # fails twice: Small Edged is dropped
        game_state.update_weapon_info('Large Blunt')
        setup.send(:check_weapon, game_state)
        game_state.instance_variable_set(:@dance_skill, 'Small Edged') # a dance pick made before the drop

        game_state.dance

        expect(game_state.dropped_as_unwieldable?('Small Edged')).to be true
        expect(game_state.weapon_skill).to be_nil
      end

      it 'still puts back a dance_skill that gain_check suppressed after one failed wield' do
        allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name == 'mace' }
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'mace' },
                                                   dance_skill: 'Small Edged', dynamic_dance_skill: false))
        setup = setup_process
        game_state.update_weapon_info('Small Edged')
        setup.send(:check_weapon, game_state) # the scimitar fails once
        game_state.send(:suppress_weapon_skill, 'Small Edged')
        game_state.update_weapon_info('Large Blunt')
        setup.send(:check_weapon, game_state)

        game_state.dance

        expect(game_state.dropped_as_unwieldable?('Small Edged')).to be false
        expect(game_state.weapon_skill).to eq('Small Edged')
      end
    end

    it 'drops the skill for the rest of the hunt with one bold message naming the skill and the weapon' do
      game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star', 'Small Blunt' => 'mace' })
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      setup.send(:check_weapon, game_state) # the first failure keeps it

      dropped = setup.send(:check_weapon, game_state)

      expect(dropped).to be true
      expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Small Blunt'])
      expect(DRC).to have_received(:message).with(morning_star_dropped).once
    end

    it 'leaves the settings hash alone' do
      settings = hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
      allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name != 'morning star' }
      game_state = real_game_state(settings)
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process

      2.times { setup.send(:check_weapon, game_state) }

      expect(game_state.weapon_training.keys).to eq(['Small Edged'])
      expect(settings.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
    end

    it 'moves to a skill whose weapon he has on the next pass, though every skill is capped' do
      game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      2.times { setup.send(:check_weapon, game_state) }

      setup.send(:determine_next_to_train, game_state, game_state.weapon_training, false)
      dropped = setup.send(:check_weapon, game_state)

      expect(game_state.weapon_skill).to eq('Small Edged')
      expect(dropped).to be false
      expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
    end

    it 'never aims with it in the offhand afterwards' do
      game_state = capped_barbarian({ 'Crossbow' => 'latchbow', 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' },
                                    aiming_trainables: ['Small Edged', 'Large Blunt'], using_light_crossbow: true)
      game_state.update_weapon_info('Large Blunt')
      setup = setup_process
      2.times { setup.send(:check_weapon, game_state) }
      game_state.update_weapon_info('Crossbow')
      Harness::DRSkill._set_xp('Large Blunt', 0)
      Harness::DRSkill._set_xp('Small Edged', 30)

      expect(game_state.determine_aiming_skill).to eq('Small Edged')
    end

    it 'sends no second wield and no second message when the same skill comes round again' do
      game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
      setup = setup_process
      game_state.update_weapon_info('Large Blunt')
      2.times { setup.send(:check_weapon, game_state) }
      game_state.update_weapon_info('Small Edged')
      setup.send(:check_weapon, game_state)
      game_state.update_weapon_info('Large Blunt') # a fixed dance_skill puts it back

      dropped = setup.send(:check_weapon, game_state)

      expect(dropped).to be false
      expect(equipment_manager).to have_received(:wield_weapon?).with('morning star', 'Large Blunt').twice
      expect(DRC).to have_received(:message).with(morning_star_dropped).once
    end

    it 'neither drops a summoned weapon skill nor ends the tick for it' do
      allow(DRStats).to receive(:moon_mage?).and_return(false)
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'hammer' },
                                                 summoned_weapons: [{ 'name' => 'Large Blunt' }]))
      allow(game_state).to receive(:prepare_summoned_weapon)
      game_state.update_weapon_info('Large Blunt')

      dropped = setup_process.send(:check_weapon, game_state)

      expect(dropped).to be false
      expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
    end

    it 'drops a Damaris weapon skill whose weapon cannot be got' do
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = real_game_state(hunt_settings(damaris_weapon_sets: { 'morning star' => ['steel morning star', 'steel scimitar'] },
                                                 weapon_training: { 'Small Edged' => 'sword', 'Large Edged' => 'steel scimitar' }))
      game_state.update_weapon_info('Large Edged')
      setup = setup_process

      2.times { setup.send(:check_weapon, game_state) }

      expect(game_state.weapon_training.keys).to eq(['Small Edged'])
    end

    it 'drops Brawling when its blowgun cannot be wielded' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Brawling' => 'blowgun' }))
      game_state.update_weapon_info('Brawling')
      setup = setup_process

      2.times { setup.send(:check_weapon, game_state) }

      expect(game_state.weapon_training.keys).to eq(['Small Edged'])
      expect(DRC).to have_received(:message)
        .with('*** combat-trainer: Could not wield blowgun for Brawling. Not training Brawling for the rest of this hunt.')
    end

    context 'with a skill that holds no weapon' do
      {
        'Brawling with empty hands'                   => ['Brawling', ''],
        'Brawling with a weapon named but no blowgun' => ['Brawling', 'brass knuckles'],
        'Tactics'                                     => ['Tactics', ''],
        'Tactics with a weapon named'                 => ['Tactics', 'sword'],
        'a weapon skill with no weapon (nil)'         => ['Small Blunt', nil],
        'a weapon skill with no weapon (empty)'       => ['Small Blunt', '']
      }.each do |what, (skill, weapon)|
        it "keeps #{what} in the rotation and says nothing" do
          # EquipmentManager#wield_weapon? answers nil for a nil or empty name.
          allow(equipment_manager).to receive(:wield_weapon?).and_return(nil)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', skill => weapon }))
          game_state.update_weapon_info(skill)

          dropped = setup_process.send(:check_weapon, game_state)

          expect(dropped).to be false
          expect(game_state.weapon_training.keys).to eq(['Small Edged', skill])
          expect(DRC).not_to have_received(:message)
        end
      end

      it 'keeps Targeted Magic when its focus cannot be wielded (a focus is not needed to cast)' do
        allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
        allow(DRCI).to receive(:get_item?).and_return(false)
        game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Targeted Magic' => 'crystal' }))
        game_state.update_weapon_info('Targeted Magic')

        dropped = setup_process.send(:check_weapon, game_state)

        expect(dropped).to be false
        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Targeted Magic'])
      end
    end

    context 'when every weapon skill has been dropped' do
      it 'says so once and trains what is left' do
        game_state = capped_barbarian({ 'Large Blunt' => 'morning star', 'Brawling' => '', 'Tactics' => '' })
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process

        2.times { setup.send(:check_weapon, game_state) }
        3.times do
          setup.send(:determine_next_to_train, game_state, game_state.weapon_training, false)
          setup.send(:check_weapon, game_state)
        end

        expect(DRC).to have_received(:message)
          .with('*** combat-trainer: No weapon in weapon_training could be wielded. Training only Brawling, Tactics.').once
        expect(['Brawling', 'Tactics']).to include(game_state.weapon_skill)
        expect(equipment_manager).to have_received(:wield_weapon?).twice
      end

      it 'says so once, stops attacking (no weapon skill left) and does not spin when nothing is left' do
        game_state = capped_barbarian({ 'Large Blunt' => 'morning star' })
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process

        2.times { setup.send(:check_weapon, game_state) }
        3.times do
          setup.send(:determine_next_to_train, game_state, game_state.weapon_training, false)
          setup.send(:check_weapon, game_state)
        end

        expect(game_state.weapon_skill).to be_nil
        expect(game_state.weapon_training).to be_empty
        expect(equipment_manager).to have_received(:wield_weapon?).twice
        expect(DRC).to have_received(:message).with(morning_star_dropped).once
        expect(DRC).to have_received(:message)
          .with('*** combat-trainer: No weapon in weapon_training could be wielded. Attacks are disabled. ' \
                'Only defensive dance actions (bob/weave/circle) will be used.').once
        expect(DRC).not_to have_received(:message).with('*** combat-trainer: No weapons configured in weapon_training.')
      end

      it 'does not say so while a weapon skill is left' do
        game_state = capped_barbarian({ 'Large Blunt' => 'morning star', 'Small Edged' => 'sword', 'Brawling' => '' })
        game_state.update_weapon_info('Large Blunt')
        setup = setup_process

        2.times { setup.send(:check_weapon, game_state) }

        expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Brawling'])
        expect(DRC).not_to have_received(:message).with(/No weapon in weapon_training could be wielded/)
      end
    end

    describe '#execute' do
      # One SetupProcess tick in a room with two goblins (not dancing, not
      # retreating), stance left alone and no armor to swap.
      def tick_process
        setup = setup_process
        { stance_override: nil, override_done: true, cycle_regalia: nil, cycle_armors: {},
          armor_hysteresis: false, cycle_armors_time: 0, last_cycle_time: Time.now }
          .each { |k, v| setup.instance_variable_set(:"@#{k}", v) }
        allow(setup).to receive(:waitrt?)
        allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin'])
        setup
      end

      [true, false].each do |parrying|
        it "ends the tick on each failed wield, so nothing attacks empty-handed, and drops the skill on the second (parrying: #{parrying})" do
          game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
          game_state.update_weapon_info('Large Blunt')
          game_state.parrying = parrying
          setup = tick_process
          allow(setup).to receive(:determine_next_to_train)

          expect(setup.execute(game_state)).to be true
          expect(game_state.weapon_training.keys).to eq(['Small Edged', 'Large Blunt'])
          expect(setup.execute(game_state)).to be true
          expect(game_state.weapon_training.keys).to eq(['Small Edged'])
        end

        it "lets the tick go on when the weapon is wielded (parrying: #{parrying})" do
          game_state = capped_barbarian({ 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' })
          game_state.update_weapon_info('Small Edged')
          game_state.parrying = parrying
          setup = tick_process
          allow(setup).to receive(:determine_next_to_train)

          expect(setup.execute(game_state)).to be false
        end
      end

      # While retreating, the weapon skill comes from the ranged skills in
      # weapon_training only. With the bow dropped none was left, and the next
      # tick kept the dropped Bow selected with no weapon name (AttackProcess
      # sent 'load my ') and printed the setup hint for an empty
      # weapon_training, though the yaml has weapons.
      context 'when retreating' do
        let(:no_weapons_configured) { '*** combat-trainer: No weapons configured in weapon_training.' }

        # Three goblins, retreat_threshold 3: retreating.
        def retreating_tick_process
          setup = tick_process
          allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin', 'goblin'])
          setup
        end

        it 'trains a melee skill once the only ranged skill is dropped, never the dropped Bow with no weapon' do
          allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name != 'longbow' }
          game_state = real_game_state(hunt_settings(weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'sword' },
                                                     retreat_threshold: 3))
          setup = retreating_tick_process
          attack = AttackProcess.allocate
          { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0 }.each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
          allow(attack).to receive(:waitrt?)
          allow(DRStats).to receive(:fatigue).and_return(100)
          sent = []
          allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }

          first_ticks = Array.new(2) { setup.execute(game_state) } # the bow fails twice
          setup.execute(game_state)
          attack.execute(game_state)

          expect(sent).not_to include('load my ')
          expect(first_ticks).to eq([true, true])
          expect(DRC).to have_received(:message)
            .with('*** combat-trainer: Could not wield longbow for Bow. Not training Bow for the rest of this hunt.')
          expect(game_state.weapon_skill).to eq('Small Edged')
          expect(game_state.weapon_name).to eq('sword')
          expect(equipment_manager).to have_received(:wield_weapon?).with('sword', 'Small Edged')
          expect(DRC).not_to have_received(:message).with(no_weapons_configured)
        end

        # The all-mindlocked check keeps the current skill when every skill it is
        # handed is at 34. While retreating that list is the ranged skills only,
        # so with Slings mindlocked it kept the dropped Bow, with no weapon name.
        it 'switches off a dropped bow to the sling when only the ranged skills it may pick are mindlocked' do
          allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name != 'longbow' }
          Harness::DRSkill._set_xp('Bow', 0)
          Harness::DRSkill._set_xp('Slings', 34)
          Harness::DRSkill._set_xp('Small Edged', 5)
          weapons = { 'Bow' => 'longbow', 'Slings' => 'sling', 'Small Edged' => 'sword' }
          game_state = real_game_state(hunt_settings(weapon_training: weapons, retreat_threshold: 3))
          setup = retreating_tick_process
          attack = AttackProcess.allocate
          { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0 }.each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
          allow(attack).to receive(:waitrt?)
          allow(DRStats).to receive(:fatigue).and_return(100)
          sent = []
          allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }

          2.times { expect(setup.execute(game_state)).to be true } # the bow fails twice
          expect(setup.execute(game_state)).to be false
          attack.execute(game_state)

          expect(game_state.weapon_skill).to eq('Slings')
          expect(game_state.weapon_name).to eq('sling')
          expect(sent).not_to include('load my ')
        end

        it 'stays on its melee skill with no ranged weapon in the yaml, without the empty weapon_training hint' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword', 'Large Blunt' => 'morning star' },
                                                     retreat_threshold: 3))
          game_state.update_weapon_info('Large Blunt')
          setup = retreating_tick_process

          2.times { setup.execute(game_state) }

          expect(game_state.weapon_skill).to eq('Large Blunt')
          expect(DRC).not_to have_received(:message).with(no_weapons_configured)
        end

        it 'picks no skill when it starts out retreating with no ranged weapon in the yaml' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'sword' }, retreat_threshold: 3))
          setup = retreating_tick_process

          setup.execute(game_state)

          expect(game_state.weapon_skill).to be_nil
          expect(equipment_manager).not_to have_received(:wield_weapon?)
        end

        it 'still gives the setup hint, once, when weapon_training is empty in the yaml' do
          game_state = real_game_state(hunt_settings(weapon_training: {}, retreat_threshold: 3))
          setup = retreating_tick_process

          2.times { setup.execute(game_state) }

          expect(game_state.weapon_skill).to be_nil
          expect(DRC).to have_received(:message).with(no_weapons_configured).once
        end
      end

      # With dynamic_dance_skill off, an empty room puts the fixed dance_skill
      # (base.yaml: Small Edged) back as the weapon skill. Once Small Edged had
      # been dropped that brought it back with no weapon name, and the next
      # occupied ticks sent 'attack' with nothing in hand.
      context 'when the dropped skill is the fixed dance_skill' do
        def attack_process
          attack = AttackProcess.allocate
          { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0 }.each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
          allow(attack).to receive(:waitrt?)
          attack
        end

        it 'does not put it back when the room empties, so nothing attacks with an empty hand when creatures return' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar' },
                                                     dance_skill: 'Small Edged', dynamic_dance_skill: false))
          setup = tick_process
          attack = attack_process
          allow(DRStats).to receive(:fatigue).and_return(100)
          sent = []
          allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }
          2.times { setup.execute(game_state) } # the scimitar fails twice: Small Edged is dropped
          allow(DRRoom).to receive(:unignored_npcs).and_return([])
          setup.execute(game_state) # the room is empty: dance
          allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin'])

          3.times do
            setup.execute(game_state)
            attack.execute(game_state)
          end

          expect(sent.grep(/\Aattack\b/)).to be_empty
          expect(game_state.weapon_skill).to be_nil
          expect(equipment_manager).to have_received(:wield_weapon?).twice
        end

        it 'forgets the dance_skill when it is the skill dropped' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'morning star' },
                                                     dance_skill: 'Small Edged', dynamic_dance_skill: false))

          2.times { game_state.drop_unwieldable_skill('Small Edged') }

          expect(game_state.instance_variable_get(:@dance_skill)).to be_nil
        end

        it 'keeps the dance_skill when another skill is dropped' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'morning star' },
                                                     dance_skill: 'Small Edged', dynamic_dance_skill: false))

          2.times { game_state.drop_unwieldable_skill('Large Blunt') }

          expect(game_state.instance_variable_get(:@dance_skill)).to eq('Small Edged')
        end

        # A dance skill picked before the drop (the dynamic pick is cached for a
        # few seconds) must not come back either.
        it 'dances with no weapon skill when the dance_skill it holds was dropped' do
          allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'morning star' },
                                                     dance_skill: 'Small Edged', dynamic_dance_skill: false))
          2.times { game_state.drop_unwieldable_skill('Small Edged') }
          game_state.instance_variable_set(:@dance_skill, 'Small Edged')

          game_state.dance

          expect(game_state.weapon_skill).to be_nil
        end

        it 'still dances on a dance_skill that is in weapon_training' do
          allow(equipment_manager).to receive(:wield_weapon?) { |name, _skill| name != 'scimitar' }
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'morning star' },
                                                     dance_skill: 'Large Blunt', dynamic_dance_skill: false))
          game_state.update_weapon_info('Small Edged')
          setup = tick_process
          2.times { setup.execute(game_state) } # Small Edged is dropped
          allow(DRRoom).to receive(:unignored_npcs).and_return([])

          setup.execute(game_state)

          expect(game_state.weapon_skill).to eq('Large Blunt')
          expect(game_state.weapon_name).to eq('morning star')
        end

        # gain_check's suppression is not a drop: the fixed dance_skill still
        # comes back for it, as it always has.
        it 'still puts back a dance_skill that gain_check suppressed' do
          game_state = real_game_state(hunt_settings(weapon_training: { 'Small Edged' => 'scimitar', 'Large Blunt' => 'morning star' },
                                                     dance_skill: 'Small Edged', dynamic_dance_skill: false))
          game_state.send(:suppress_weapon_skill, 'Small Edged')

          game_state.dance

          expect(game_state.weapon_skill).to eq('Small Edged')
        end
      end

      it 'gives the setup hint, once, when weapon_training is empty in the yaml' do
        game_state = real_game_state(hunt_settings(weapon_training: {}))
        setup = tick_process

        2.times { setup.execute(game_state) }

        expect(game_state.weapon_skill).to be_nil
        expect(DRC).to have_received(:message).with('*** combat-trainer: No weapons configured in weapon_training.').once
      end
    end
  end

  # dr-scripts #8392. A Moon Mage whose other skills are all moon-blade skills
  # skips those until a moonblade is up. When the skill being trained has left
  # weapon_training (its weapon could not be wielded, or gain_check suppressed
  # it), nothing replaced it: it stayed selected with no weapon name, so a Bow
  # sent 'load my ' with no item on every tick. With no replacement the weapon
  # skill is now cleared and the character dances until a moonblade is up.
  #
  # These run whole SetupProcess and AttackProcess ticks on a real GameState
  # built from base.yaml (suppress and drop included), so they sit with this
  # describe's equipment_manager, hunt_settings, real_game_state and
  # track_hands rather than with the gs_double examples of
  # SetupProcess#determine_next_to_train, which cannot run those paths.
  describe 'SetupProcess#determine_next_to_train when no skill can replace one that left weapon_training' do
    # One SetupProcess tick in a room with two goblins (not dancing, not
    # retreating), stance left alone and no armor to swap.
    def tick_process
      setup = SetupProcess.allocate
      { equipment_manager: equipment_manager, firing_check: 0, ignore_weapon_mindstate: false,
        offhand_trainables: false, priority_weapons: [], stance_override: nil, override_done: true,
        cycle_regalia: nil, cycle_armors: {}, armor_hysteresis: false, cycle_armors_time: 0,
        last_cycle_time: Time.now }.each { |k, v| setup.instance_variable_set(:"@#{k}", v) }
      allow(setup).to receive(:waitrt?)
      allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin'])
      setup
    end

    def attack_process
      attack = AttackProcess.allocate
      { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0 }.each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
      allow(attack).to receive(:waitrt?)
      attack
    end

    # A Moon Mage with Small Edged on a summoned moonblade and no moonblade up
    # yet. What GameState#prepare_summoned_weapon is asked for is kept in
    # +summons+.
    def moon_mage_without_moonblade(summons, **settings)
      allow(DRStats).to receive(:moon_mage?).and_return(true)
      allow(DRStats).to receive(:fatigue).and_return(100)
      allow(DRCMM).to receive(:moon_used_to_summon_weapon).and_return(nil)
      game_state = real_game_state(hunt_settings(summoned_weapons: [{ 'name' => 'Small Edged' }], **settings))
      allow(game_state).to receive(:prepare_summoned_weapon) { |already_out| summons << already_out }
      game_state
    end

    it 'clears a Bow dropped as unwieldable and only dances, sending no unnamed load or stow, until a moonblade is up' do
      track_hands(wields: false)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'moonblade' })
      setup = tick_process
      attack = attack_process
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }
      2.times { setup.execute(game_state) } # picks Bow; the longbow fails twice: Bow is dropped
      sent.clear # the 'aim stop' before each wield

      2.times do
        setup.execute(game_state)
        attack.execute(game_state)
      end

      expect(sent).not_to include('load my ')
      expect(game_state.weapon_skill).to be_nil
      expect(sent.grep(/\A(?:load|attack|aim|shoot|fire)\b/)).to be_empty
      expect(equipment_manager).to have_received(:wield_weapon?).with('longbow', 'Bow').twice
      expect(equipment_manager).not_to have_received(:stow_weapon) # the longbow never came out
    end

    it 'clears the dropped Bow when a retreat starts right after the drop, sending no unnamed load' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'moonblade' },
                                                   retreat_threshold: 3)
      setup = tick_process
      attack = attack_process
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }
      2.times { setup.execute(game_state) } # picks Bow; the longbow fails twice: Bow is dropped
      sent.clear # the 'aim stop' before each wield
      allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin', 'goblin'])

      2.times do
        setup.execute(game_state)
        attack.execute(game_state)
      end

      expect(sent).not_to include('load my ')
      expect(game_state.weapon_skill).to be_nil
    end

    it 'trains the moon-blade skill once a moonblade is up after the clear, putting nothing away' do
      track_hands(wields: false)
      summons = []
      game_state = moon_mage_without_moonblade(summons, weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'moonblade' })
      setup = tick_process
      3.times { setup.execute(game_state) } # Bow is dropped, then cleared
      allow(DRCMM).to receive(:moon_used_to_summon_weapon).and_return('katamba')

      tick_ended = setup.execute(game_state)

      expect(tick_ended).to be false
      expect(game_state.weapon_skill).to eq('Small Edged')
      expect(game_state.weapon_name).to eq('moonblade')
      expect(summons).to eq([nil])
      expect(equipment_manager).not_to have_received(:stow_weapon)
    end

    it 'clears Large Blunt when gain_check suppresses it while the moonblade is down, and puts its weapon away' do
      track_hands
      allow(DRC).to receive(:message)
      Harness::DRSkill._set_xp('Large Blunt', 5)
      Harness::DRSkill._set_xp('Small Edged', 0)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'moonblade' },
                                                   combat_trainer_gain_check: 1)
      setup = tick_process
      setup.execute(game_state) # picks Large Blunt and wields the morning star

      3.times do # three passes of one attack each with no mindstate gain
        game_state.action_taken(1)
        setup.execute(game_state)
      end

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Large Blunt due to skill not training')
      expect(game_state.weapon_skill).to be_nil
      expect(equipment_manager).to have_received(:stow_weapon).with('morning star').once
    end

    it 'keeps a sole skill that is still in weapon_training when it is done and nothing else can be picked' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Large Blunt' => 'morning star', 'Small Edged' => 'moonblade' })
      setup = tick_process
      setup.execute(game_state) # picks Large Blunt and wields the morning star
      game_state.action_taken(10) # Large Blunt is done (combat_trainer_action_count 10)

      setup.execute(game_state)

      expect(game_state.weapon_skill).to eq('Large Blunt')
      expect(game_state.weapon_name).to eq('morning star')
      expect(equipment_manager).to have_received(:wield_weapon?).once
    end

    it 'keeps the moon-blade skill being trained when the moonblade is gone and the only other skill needs one too' do
      summons = []
      game_state = moon_mage_without_moonblade(summons, weapon_training: { 'Small Edged' => 'moonblade', 'Large Edged' => 'moonblade' },
                                                        summoned_weapons: [{ 'name' => 'Small Edged' }, { 'name' => 'Large Edged' }])
      game_state.update_weapon_info('Small Edged')
      setup = tick_process
      setup.execute(game_state) # the moonblade is shaped for Small Edged
      game_state.action_taken(10) # Small Edged is done; the moonblade has faded

      setup.execute(game_state)

      expect(game_state.weapon_skill).to eq('Small Edged')
      expect(summons).to eq([nil])
    end

    it 'retries a Bow whose longbow failed once, rather than clearing it, when it is done and nothing else can be picked' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(false, true)
      Harness::DRSkill._set_xp('Bow', 34) # Bow is done on every pass
      Harness::DRSkill._set_xp('Small Edged', 0)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Bow' => 'longbow', 'Small Edged' => 'moonblade' })
      setup = tick_process
      setup.execute(game_state) # picks Bow: the longbow fails once

      tick_ended = setup.execute(game_state)

      expect(tick_ended).to be false
      expect(game_state.weapon_skill).to eq('Bow')
      expect(equipment_manager).to have_received(:wield_weapon?).with('longbow', 'Bow').twice
      expect(game_state.weapon_training.keys).to eq(['Bow', 'Small Edged'])
    end

    it 'picks the usable ranged skill while retreating when the skill being trained was suppressed' do
      allow(equipment_manager).to receive(:wield_weapon?).and_return(true)
      game_state = moon_mage_without_moonblade([], weapon_training: { 'Large Blunt' => 'morning star', 'Bow' => 'longbow',
                                                                      'Small Edged' => 'moonblade' }, retreat_threshold: 3)
      game_state.update_weapon_info('Large Blunt')
      game_state.send(:suppress_weapon_skill, 'Large Blunt')
      setup = tick_process
      allow(DRRoom).to receive(:unignored_npcs).and_return(['goblin', 'goblin', 'goblin'])

      setup.execute(game_state)

      expect(game_state.weapon_skill).to eq('Bow')
      expect(equipment_manager).to have_received(:wield_weapon?).with('longbow', 'Bow')
    end
  end

  # dr-scripts #8391: while a light crossbow was aimed, the offhand skill's
  # weapon was wielded with no look at the answer. A knife left at home stayed
  # the first offhand choice on every pass: the left-hand jabs went out with
  # nothing in hand, the knife was put away, and the skill was never dropped.
  describe 'AttackProcess#attack_aimed when the aiming offhand weapon cannot be wielded' do
    let(:knife_lost_message) do
      '*** combat-trainer: Could not wield knife in the offhand for Small Edged. ' \
        'Not training Small Edged in the offhand for the rest of this hunt.'
    end

    # An AttackProcess aiming a loaded crossbow, a minute before the shot, so
    # each call is one offhand pass.
    def aiming_attack(**ivars)
      attack = AttackProcess.allocate
      { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0, use_overrides_for_aiming_trainables: false }
        .merge(ivars).each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
      allow(attack).to receive(:waitrt?)
      attack
    end

    # A real GameState holding a loaded light crossbow, with +settings+ on top.
    def crossbow_loaded(**settings)
      game_state = real_game_state(hunt_settings(using_light_crossbow: true, **settings))
      game_state.update_weapon_info('Crossbow')
      game_state.loaded = true
      game_state
    end

    # Records every command sent and answers each with Roundtime.
    def record_commands
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| (sent << command) && 'Roundtime' }
      sent
    end

    before(:each) do
      Harness::DRSkill._set_xp('Small Edged', 0)
      Harness::DRSkill._set_xp('Small Blunt', 10)
    end

    it 'sends no left-hand jab and puts nothing away when the knife cannot be wielded' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'])
      sent = record_commands

      aiming_attack.send(:attack_aimed, nil, game_state)

      expect(sent).to eq([])
      expect(equipment_manager).not_to have_received(:stow_weapon)
      expect(game_state.determine_aiming_skill).to eq('Small Edged')
      expect(DRC).not_to have_received(:message)
    end

    # A GET that worked can still fail the wield (the swap to the left hand failed):
    # the knife is then in a hand, and it goes away instead of staying there.
    it 'puts the knife away when its wield failed but a hand holds it, and still sends no left-hand jab' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      allow(DRCI).to receive(:in_hands?).and_return(true)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'])
      sent = record_commands

      aiming_attack.send(:attack_aimed, nil, game_state)

      expect(sent).to eq([])
      expect(equipment_manager).to have_received(:stow_weapon).with('knife').once
    end

    it 'stops trying the knife after the second failure in a row and says so once' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'])
      attack = aiming_attack
      sent = record_commands

      3.times { attack.send(:attack_aimed, nil, game_state) }

      expect(equipment_manager).to have_received(:wield_weapon_offhand?).with('knife', 'Small Edged').twice
      expect(DRC).to have_received(:message).with(knife_lost_message).once
      expect(sent).to eq([])
      expect(game_state.determine_aiming_skill).to be_nil
    end

    it 'keeps Small Edged after one failure and jabs with the knife when the retry works' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false, true)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'], attack_overrides: { 'Small Edged' => 'jab' })
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      sent = record_commands
      attack.send(:attack_aimed, nil, game_state) # the knife fails once

      attack.send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['jab left', 'jab left', 'jab left'])
      expect(equipment_manager).to have_received(:stow_weapon).with('knife').once
      expect(DRC).not_to have_received(:message)
    end

    it 'counts again from one after a wield that works, so two failures with a success between keep Small Edged' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false, true, false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'], attack_overrides: { 'Small Edged' => 'jab' })
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      record_commands

      3.times { attack.send(:attack_aimed, nil, game_state) }

      expect(DRC).not_to have_received(:message)
      expect(game_state.determine_aiming_skill).to eq('Small Edged')
    end

    it 'jabs with the mace for Small Blunt once the knife is dropped' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?) { |weapon, _skill| weapon == 'mace' }
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife', 'Small Blunt' => 'mace' },
                                   aiming_trainables: ['Small Edged', 'Small Blunt'],
                                   attack_overrides: { 'Small Edged' => 'jab', 'Small Blunt' => 'jab' })
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      sent = record_commands
      2.times { attack.send(:attack_aimed, nil, game_state) } # Small Edged has the lower rate; the knife fails twice

      attack.send(:attack_aimed, nil, game_state)

      expect(equipment_manager).to have_received(:wield_weapon_offhand?).with('mace', 'Small Blunt').once
      expect(sent).to eq(['jab left', 'jab left', 'jab left'])
      expect(equipment_manager).to have_received(:stow_weapon).with('mace').once
    end

    it 'keeps Small Edged in weapon_training for the main hand after dropping it from the offhand' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'])
      attack = aiming_attack
      record_commands

      2.times { attack.send(:attack_aimed, nil, game_state) }

      expect(game_state.weapon_training).to eq({ 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' })
      expect(game_state.dropped_as_unwieldable?('Small Edged')).to be false
    end

    it 'does not count an offhand failure towards dropping Small Edged from the main hand' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                   aiming_trainables: ['Small Edged'])
      record_commands
      aiming_attack.send(:attack_aimed, nil, game_state) # one offhand failure

      dropped = game_state.drop_unwieldable_skill('Small Edged') # its first main-hand failure

      expect(dropped).to be false
      expect(game_state.weapon_training.keys).to include('Small Edged')
    end

    it 'tries the knife in the offhand again on a new hunt' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      settings = hunt_settings(using_light_crossbow: true, weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                               aiming_trainables: ['Small Edged'])
      first_hunt = real_game_state(settings)
      first_hunt.update_weapon_info('Crossbow')
      first_hunt.loaded = true
      record_commands
      2.times { aiming_attack.send(:attack_aimed, nil, first_hunt) }

      next_hunt = real_game_state(settings)
      next_hunt.update_weapon_info('Crossbow')

      expect(first_hunt.determine_aiming_skill).to be_nil
      expect(next_hunt.determine_aiming_skill).to eq('Small Edged')
      expect(settings.weapon_training).to eq({ 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' })
    end

    it 'still gouges with an empty left hand for Brawling, which holds no weapon' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Brawling' => '' },
                                   aiming_trainables: ['Brawling'], attack_overrides: { 'Brawling' => 'gouge' })
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      sent = record_commands

      2.times { attack.send(:attack_aimed, nil, game_state) }

      expect(sent).to eq(['gouge left'] * 6)
      expect(equipment_manager).not_to have_received(:wield_weapon_offhand?)
      expect(game_state.determine_aiming_skill).to eq('Brawling')
    end

    it 'records no offhand training for a failed wield, so the offhand gain check does not judge the skill before it twice' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?) { |weapon, _skill| weapon == 'mace' }
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife', 'Small Blunt' => 'mace' },
                                   aiming_trainables: ['Small Edged', 'Small Blunt'], combat_trainer_offhand_gain_check: 1,
                                   attack_overrides: { 'Small Edged' => 'jab', 'Small Blunt' => 'jab' })
      Harness::DRSkill._set_xp('Small Blunt', 5)
      game_state.offhand_last_exp = 5 # Small Blunt trained last pass and gained nothing
      game_state.last_offhand_skill = 'Small Blunt'
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      sent = record_commands
      2.times { attack.send(:attack_aimed, nil, game_state) } # the knife fails twice

      attack.send(:attack_aimed, nil, game_state)

      expect(DRC).not_to have_received(:message).with(/Suppressing/)
      expect(sent).to eq(['jab left', 'jab left', 'jab left'])
      expect(game_state.last_offhand_skill).to eq('Small Blunt')
    end

    it 'still suppresses Small Blunt in the offhand on its second pass without gain when knife failures come between' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?) { |weapon, _skill| weapon == 'mace' }
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife', 'Small Blunt' => 'mace' },
                                   aiming_trainables: ['Small Edged', 'Small Blunt'], combat_trainer_offhand_gain_check: 1,
                                   attack_overrides: { 'Small Edged' => 'jab', 'Small Blunt' => 'jab' })
      Harness::DRSkill._set_xp('Small Blunt', 5)
      game_state.offhand_last_exp = 5 # Small Blunt trained last pass and gained nothing
      game_state.last_offhand_skill = 'Small Blunt'
      attack = aiming_attack(use_overrides_for_aiming_trainables: true)
      record_commands
      2.times { attack.send(:attack_aimed, nil, game_state) } # the knife fails twice
      attack.send(:attack_aimed, nil, game_state) # Small Blunt trains again and still gains nothing

      pick = game_state.determine_aiming_skill

      expect(DRC).to have_received(:message).with('***STATUS*** Suppressing Small Blunt in offhand due to skill not training')
      expect(pick).to be_nil
    end

    it 'picks nothing up for a thrown skill with no weapon named in weapon_training' do
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(false)
      game_state = crossbow_loaded(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => '' },
                                   aiming_trainables: ['Light Thrown'], attack_overrides: { 'Light Thrown' => 'throw' })
      sent = record_commands

      aiming_attack(use_overrides_for_aiming_trainables: true).send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['throw left', 'throw left', 'throw left'])
    end
  end

  # The pick-up after each aiming action is skipped only when the action sent
  # was a whip. Before, the skip read the attack
  # override, which is set only with use_overrides_for_aiming_trainables, so
  # every other branch called include? on nil and worked only under Lich's
  # NilClass patch (the suite does not load it).
  describe 'AttackProcess#attack_aimed picking the offhand weapon back up' do
    # An AttackProcess aiming a loaded light crossbow, a minute before the
    # shot, so each call is one offhand pass.
    def attack_before_the_shot(**ivars)
      attack = AttackProcess.allocate
      { hide_type: 'hide', firing_timer: Time.now + 60, firing_check: 0, use_overrides_for_aiming_trainables: false }
        .merge(ivars).each { |k, v| attack.instance_variable_set(:"@#{k}", v) }
      allow(attack).to receive(:waitrt?)
      attack
    end

    # A real GameState holding a loaded light crossbow, its offhand wield
    # working, with +settings+ on top.
    def loaded_with_offhand(**settings)
      allow(equipment_manager).to receive(:wield_weapon_offhand?).and_return(true)
      game_state = real_game_state(hunt_settings(using_light_crossbow: true, **settings))
      game_state.update_weapon_info('Crossbow')
      game_state.loaded = true
      game_state
    end

    # Records every command sent; a get is answered 'You pick up', anything
    # else 'Roundtime'.
    def record_commands
      sent = []
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        command.start_with?('get ') ? 'You pick up' : 'Roundtime'
      end
      sent
    end

    it 'lobs the dart and picks it up after each lob without an attack override' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => 'dart' },
                                       aiming_trainables: ['Light Thrown'])
      sent = record_commands

      attack_before_the_shot.send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['lob left', 'get my dart'] * 3)
      expect(equipment_manager).to have_received(:stow_weapon).with('dart')
    end

    it 'jabs with the knife and picks nothing up without an attack override' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' },
                                       aiming_trainables: ['Small Edged'])
      sent = record_commands

      attack_before_the_shot.send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['jab left'] * 3)
    end

    it 'gouges with an empty left hand and picks nothing up for Brawling' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Brawling' => '' },
                                       aiming_trainables: ['Brawling'])
      sent = record_commands

      attack_before_the_shot.send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['gouge left'] * 3)
    end

    it 'runs the Tactics actions and picks nothing up' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow' }, aiming_trainables: ['Tactics'])
      sent = record_commands

      attack_before_the_shot.send(:attack_aimed, nil, game_state)

      expect(sent).to eq($tactics_actions)
    end

    it 'still picks up a whip after lobbing it, as it always has' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => 'leather whip' },
                                       aiming_trainables: ['Light Thrown'])
      sent = record_commands

      attack_before_the_shot.send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['lob left', 'get my leather whip'] * 3)
    end

    it 'picks nothing up after whipping with a whip attack override' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => 'leather whip' },
                                       aiming_trainables: ['Light Thrown'], attack_overrides: { 'Light Thrown' => 'whip' })
      sent = record_commands

      attack_before_the_shot(use_overrides_for_aiming_trainables: true).send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['whip left'] * 3)
    end

    it 'picks up after each throw with a thrown attack override that is not a whip' do
      game_state = loaded_with_offhand(weapon_training: { 'Crossbow' => 'latchbow', 'Light Thrown' => 'dart' },
                                       aiming_trainables: ['Light Thrown'], attack_overrides: { 'Light Thrown' => 'throw' })
      sent = record_commands

      attack_before_the_shot(use_overrides_for_aiming_trainables: true).send(:attack_aimed, nil, game_state)

      expect(sent).to eq(['throw left', 'get my dart'] * 3)
    end
  end

  describe 'GameState#drop_unwieldable_offhand_skill' do
    it 'never counts or drops Tactics or empty-handed Brawling, which hold no weapon' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Brawling' => '' }))

      dropped = Array.new(3) { [game_state.drop_unwieldable_offhand_skill('Tactics'), game_state.drop_unwieldable_offhand_skill('Brawling')] }

      expect(dropped.flatten).to all(be false)
      expect(DRC).not_to have_received(:message)
    end

    it 'keeps the skill on the first failure and drops it on the second in a row' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' }))

      results = Array.new(2) { game_state.drop_unwieldable_offhand_skill('Small Edged') }

      expect(results).to eq([false, true])
    end

    it "leaves the main hand's count alone, so a main weapon that failed once is still dropped on its next failure" do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Large Blunt' => 'morning star', 'Small Blunt' => 'mace',
                                                                    'Small Edged' => 'knife' }))
      game_state.update_weapon_info('Large Blunt')
      game_state.drop_unwieldable_skill('Large Blunt') # the morning star fails once
      game_state.clear_failed_offhand_wields('Small Edged') # the knife reaches the offhand
      game_state.update_weapon_info('Small Blunt')
      game_state.update_weapon_info('Large Blunt')

      dropped = game_state.drop_unwieldable_skill('Large Blunt')

      expect(dropped).to be true
    end

    it 'does not drop or report again a skill the offhand already skips' do
      game_state = real_game_state(hunt_settings(weapon_training: { 'Crossbow' => 'latchbow', 'Small Edged' => 'knife' }))
      2.times { game_state.drop_unwieldable_offhand_skill('Small Edged') }

      dropped_again = game_state.drop_unwieldable_offhand_skill('Small Edged')

      expect(dropped_again).to be false
      expect(DRC).to have_received(:message).with(/Could not wield knife in the offhand/).once
    end
  end
end

# ===================================================================
# GameState -- offense/defense gates
# These methods control whether an empath can attack. Getting them
# wrong causes empathic shock (permanent character penalty).
# ===================================================================
RSpec.describe GameState do
  before(:each) { ct_setup }

  # Focused builder: only the fields that matter for offense/defense.
  def build_offense_state(empath: false, permashocked: false, construct: false, undead: false, innocence: false)
    gs = GameState.allocate
    gs.instance_variable_set(:@is_empath, empath)
    gs.instance_variable_set(:@is_permashocked, permashocked)
    gs.instance_variable_set(:@construct_mode, construct)
    gs.instance_variable_set(:@undead_mode, undead)
    gs.instance_variable_set(:@innocence_mode, innocence)
    gs.instance_variable_set(:@ignored_npcs, [])
    gs.instance_variable_set(:@retreat_threshold, nil)
    gs.instance_variable_set(:@dance_threshold, 1)
    gs.instance_variable_set(:@dancing, false)
    gs.instance_variable_set(:@retreating, false)
    gs
  end

  describe '#is_permashocked?' do
    it('non-empath returns true') { expect(build_offense_state.is_permashocked?).to be true }
    it('empath + permashocked returns true') { expect(build_offense_state(empath: true, permashocked: true).is_permashocked?).to be true }
    it('empath without permashocked returns false') { expect(build_offense_state(empath: true).is_permashocked?).to be false }
  end

  describe '#is_offense_allowed?' do
    it('non-empath always allowed') { expect(build_offense_state.is_offense_allowed?).to be true }
    it('permashocked empath allowed') { expect(build_offense_state(empath: true, permashocked: true).is_offense_allowed?).to be true }
    it('construct mode empath allowed') { expect(build_offense_state(empath: true, construct: true).is_offense_allowed?).to be true }

    it 'undead mode empath allowed only when Absolution active' do
      gs = build_offense_state(empath: true, undead: true)
      allow(DRSpells).to receive(:active_spells).and_return({ 'Absolution' => 100 })
      expect(gs.is_offense_allowed?).to be true
    end

    it 'undead mode empath blocked when Absolution is NOT active' do
      gs = build_offense_state(empath: true, undead: true)
      allow(DRSpells).to receive(:active_spells).and_return({})
      expect(gs.is_offense_allowed?).to be false
    end

    it 'empath with all flags false is blocked' do
      gs = build_offense_state(empath: true, permashocked: false, construct: false, undead: false)
      allow(DRSpells).to receive(:active_spells).and_return({})
      expect(gs.is_offense_allowed?).to be false
    end

    # BUG-FINDING: Absolution drop mid-hunt changes offense state dynamically
    it 'blocks offense when Absolution drops mid-hunt' do
      gs = build_offense_state(empath: true, undead: true)
      allow(DRSpells).to receive(:active_spells).and_return({ 'Absolution' => 100 })
      expect(gs.is_offense_allowed?).to be true

      allow(DRSpells).to receive(:active_spells).and_return({})
      expect(gs.is_offense_allowed?).to be false
    end

    # BUG-FINDING: construct mode + NOT permashocked means shock warning should still drop spells
    it 'construct mode empath is offense-allowed but NOT permashocked' do
      gs = build_offense_state(empath: true, construct: true)
      expect(gs.is_offense_allowed?).to be true
      expect(gs.is_permashocked?).to be false
    end
  end

  describe '#can_face?' do
    it('returns false in innocence mode') { expect(build_offense_state(innocence: true).can_face?).to be false }

    it 'returns false with empty room' do
      DRRoom.npcs = []
      expect(build_offense_state.can_face?).to be false
    end

    it 'returns true with npcs and no innocence' do
      DRRoom.npcs = ['rat']
      expect(build_offense_state.can_face?).to be true
    end

    # BUG-FINDING: innocence blocks can_face even with npcs present
    it 'innocence overrides NPC presence' do
      DRRoom.npcs = ['rat']
      expect(build_offense_state(innocence: true).can_face?).to be false
    end
  end

  describe '#can_engage?' do
    it('returns false when can_face? is false') { expect(build_offense_state(innocence: true).can_engage?).to be false }

    it 'returns false when retreating' do
      DRRoom.npcs = ['rat']
      gs = build_offense_state
      gs.instance_variable_set(:@retreating, true)
      expect(gs.can_engage?).to be false
    end

    it 'returns true when npcs present, not retreating, not innocent' do
      DRRoom.npcs = ['rat']
      expect(build_offense_state.can_engage?).to be true
    end
  end

  # ---- NPC handling ----

  describe '#update_room_npcs' do
    def build_npc_state(ignored: [], dance_threshold: 1, retreat_threshold: nil)
      gs = GameState.allocate
      gs.instance_variable_set(:@ignored_npcs, ignored)
      gs.instance_variable_set(:@dance_threshold, dance_threshold)
      gs.instance_variable_set(:@retreat_threshold, retreat_threshold)
      gs.instance_variable_set(:@dancing, false)
      gs.instance_variable_set(:@retreating, false)
      gs
    end

    it('filters ignored npcs') do
      DRRoom.npcs = %w[rat kobold gremlin]
      gs = build_npc_state(ignored: ['gremlin'])
      gs.update_room_npcs
      expect(gs.npcs).to eq(%w[rat kobold])
    end

    it('sets dancing when npc count <= threshold') do
      DRRoom.npcs = ['rat']
      gs = build_npc_state(dance_threshold: 1)
      gs.update_room_npcs
      expect(gs.dancing?).to be true
    end

    it('clears dancing when npc count > threshold') do
      DRRoom.npcs = %w[rat kobold gremlin]
      gs = build_npc_state(dance_threshold: 1)
      gs.update_room_npcs
      expect(gs.dancing?).to be false
    end

    it('sets dancing on empty room') do
      DRRoom.npcs = []
      gs = build_npc_state(dance_threshold: 0)
      gs.update_room_npcs
      expect(gs.dancing?).to be true
    end

    it('sets retreating at threshold boundary') do
      DRRoom.npcs = %w[rat kobold]
      gs = build_npc_state(dance_threshold: 0, retreat_threshold: 2)
      gs.update_room_npcs
      expect(gs.retreating?).to be true
    end

    it('retreat_threshold nil never retreats') do
      DRRoom.npcs = %w[rat kobold gremlin]
      gs = build_npc_state(retreat_threshold: nil)
      gs.update_room_npcs
      expect(gs.retreating?).to be_falsy
    end

    # BUG-FINDING: all npcs ignored leaves empty room
    it 'all-ignored npcs produces empty list and dancing' do
      DRRoom.npcs = %w[rat kobold]
      gs = build_npc_state(ignored: %w[rat kobold], dance_threshold: 0)
      gs.update_room_npcs
      expect(gs.npcs).to eq([])
      expect(gs.dancing?).to be true
    end

    # BUG-FINDING: dance_threshold 0 with 1 npc is NOT dancing (off-by-one)
    it 'dance_threshold 0 with 1 npc is not dancing' do
      DRRoom.npcs = ['rat']
      gs = build_npc_state(dance_threshold: 0)
      gs.update_room_npcs
      expect(gs.dancing?).to be false
    end

    # ignored_npcs entries may name one creature by full name (issue #7666).
    # DRRoom.unignored_npcs (lich-5) owns that rule and is tested there; these
    # stub it and check the script hands it the ignore list and counts
    # what it returns.
    context 'with a full-name ignore entry' do
      it 'counts only what DRRoom.unignored_npcs leaves of duplicate same-noun npcs' do
        DRRoom.npcs = %w[leopard leopard rat]
        allow(DRRoom).to receive(:unignored_npcs).and_return(%w[leopard rat])
        gs = build_npc_state(ignored: ['spectral white leopard'], dance_threshold: 1, retreat_threshold: 2)
        gs.update_room_npcs
        expect(DRRoom).to have_received(:unignored_npcs).with(['spectral white leopard'])
        expect(gs.npcs).to eq(%w[leopard rat])
        expect(gs.dancing?).to be false
        expect(gs.retreating?).to be true
      end

      it 'still drops every same-noun npc for a plain noun entry' do
        DRRoom.npcs = %w[leopard leopard rat]
        gs = build_npc_state(ignored: ['leopard'], dance_threshold: 1)
        gs.update_room_npcs
        expect(gs.npcs).to eq(['rat'])
        expect(gs.dancing?).to be true
      end

      it 'keeps a live same-noun npc and does not count a dead one' do
        DRRoom.npcs = ['leopard']
        DRRoom.dead_npcs = ['leopard']
        gs = build_npc_state(ignored: ['spectral white leopard'], dance_threshold: 0)
        gs.update_room_npcs
        expect(gs.npcs).to eq(['leopard'])
        expect(gs.dancing?).to be false
      end

      it 'passes an unset ignore list as an empty one' do
        DRRoom.npcs = %w[leopard leopard]
        allow(DRRoom).to receive(:unignored_npcs).and_call_original
        gs = build_npc_state(ignored: nil)
        gs.update_room_npcs
        expect(DRRoom).to have_received(:unignored_npcs).with([])
        expect(gs.npcs).to eq(%w[leopard leopard])
      end

      it 'treats an empty room as empty and dancing' do
        DRRoom.npcs = []
        gs = build_npc_state(ignored: ['spectral white leopard'], dance_threshold: 0)
        gs.update_room_npcs
        expect(gs.npcs).to eq([])
        expect(gs.dancing?).to be true
      end
    end
  end

  describe '#npcs' do
    it 'recomputes from DRRoom on every call (no stale data)' do
      gs = GameState.allocate
      gs.instance_variable_set(:@ignored_npcs, [])
      DRRoom.npcs = ['rat']
      expect(gs.npcs).to eq(['rat'])
      DRRoom.npcs = ['kobold']
      expect(gs.npcs).to eq(['kobold'])
    end

    it 'honors a full-name ignore entry before the first update_room_npcs' do
      gs = GameState.allocate
      gs.instance_variable_set(:@ignored_npcs, ['spectral white leopard'])
      DRRoom.npcs = %w[leopard leopard]
      allow(DRRoom).to receive(:unignored_npcs).with(['spectral white leopard']).and_return(['leopard'])
      expect(gs.npcs).to eq(['leopard'])
    end
  end

  # ---- engage chain (rush/stomp/pounce) ----

  describe '#rush' do
    def build_rush_state(empath: false, permashocked: false, shield: nil, rush_to_engage: false)
      gs = GameState.allocate
      gs.instance_variable_set(:@is_empath, empath)
      gs.instance_variable_set(:@is_permashocked, permashocked)
      gs.instance_variable_set(:@construct_mode, false)
      gs.instance_variable_set(:@undead_mode, false)
      gs.instance_variable_set(:@rush_shield, shield)
      gs.instance_variable_set(:@rush_to_engage, rush_to_engage)
      gs.instance_variable_set(:@rush_retreat_skip, false)
      gs.instance_variable_set(:@rush_engage_only, false)
      gs.instance_variable_set(:@ignored_npcs, [])
      gs.instance_variable_set(:@dancing, false)
      gs.instance_variable_set(:@retreating, false)
      gs.instance_variable_set(:@charged_maneuvers, { 'Shield Usage' => 'rush' })
      gs.instance_variable_set(:@cooldown_timers, {})
      allow(DRSpells).to receive(:active_spells).and_return({})
      gs
    end

    # BUG-FINDING: documents the gap fixed in PR #7415.
    # On main (unfixed), rush does NOT check is_offense_allowed?, so a
    # non-permashocked empath with rush configured WILL execute the maneuver.
    # After the fix merges, change this to: expect(gs.rush).to be false
    it 'blocks a non-permashocked empath from rush (offense not allowed)' do
      DRRoom.npcs = ['rat']
      gs = build_rush_state(empath: true, shield: 'shield', rush_to_engage: true)
      # is_offense_allowed? is false for a non-permashocked empath (is_permashocked?
      # returns false), so rush short-circuits before any maneuver, per PR #7355.
      expect(gs.rush).to be_falsy
    end

    it('blocks when retreating') do
      gs = build_rush_state(shield: 'shield')
      allow(gs).to receive(:retreating?).and_return(true)
      expect(gs.rush).to be_falsy
    end

    it('blocks when left hand occupied') do
      $left_hand = 'sword'
      gs = build_rush_state(shield: 'shield')
      allow(gs).to receive(:retreating?).and_return(false)
      expect(gs.rush).to be false
    end

    it('blocks when no rush_shield') { expect(build_rush_state.rush).to be false }

    it 'blocks when no npcs' do
      DRRoom.npcs = []
      gs = build_rush_state(shield: 'shield', rush_to_engage: true)
      allow(gs).to receive(:retreating?).and_return(false)
      allow(gs).to receive(:loaded).and_return(false)
      expect(gs.rush).to be false
    end

    it('blocks when rush_to_engage false') do
      DRRoom.npcs = ['rat']
      gs = build_rush_state(shield: 'shield', rush_to_engage: false)
      allow(gs).to receive(:retreating?).and_return(false)
      allow(gs).to receive(:loaded).and_return(false)
      expect(gs.rush).to be false
    end
  end

  describe '#use_charged_maneuver engaged reply' do
    include GameLineFeed

    def rush_state
      gs = GameState.allocate
      gs.instance_variable_set(:@charged_maneuvers, { 'Shield Usage' => 'rush' })
      gs.instance_variable_set(:@cooldown_timers, {})
      gs.instance_variable_set(:@rush_shield, 'shield')
      gs.instance_variable_set(:@rush_retreat_skip, false)
      gs.instance_variable_set(:@equipment_manager, double('EquipmentManager', stow_weapon: nil))
      allow(gs).to receive(:wield_specific_weapon)
      allow(gs).to receive(:waitrt?)
      allow(DRC).to receive(:retreat)
      gs
    end

    # Stand-in success reply: one of the maneuver success lines the method lists.
    let(:success) { 'You lower your shoulders and rush at the goblin.' }

    it 'retreats and retries when the game says the creature is engaged' do
      gs = rush_state
      bput_replying('The goblin is already engaged to you.')
      expect(gs.use_charged_maneuver('rush')).to be false
      expect(DRC).to have_received(:retreat).at_least(:once)
    end

    it 'does not retreat for another player saying it' do
      ['[General][Mallory] "the goblin is already engaged to you"', 'Mallory says, "it is already engaged to you"',
       'Mallory whispers, "is already engaged to you"'].each do |spoof|
        gs = rush_state
        bput_replying(spoof, success)
        expect(gs.use_charged_maneuver('rush')).to be true
        expect(gs.instance_variable_get(:@cooldown_timers)['rush']).to be > Time.now
      end
      expect(DRC).not_to have_received(:retreat)
    end
  end

  describe '#use_charged_maneuver out-of-range retry cap' do
    # The real AttackProcess matchers, so 'ct-attack-out-of-range' is set the way the game
    # stream sets it.
    before(:each) do
      AttackProcess.new(OpenStruct.new)
      DRStats.guild = 'Paladin'
      $left_hand = nil
    end

    # A shield-rush user training Small Edged with cleave, facing one goblin, and every
    # maneuver ready. Wielding and stowing the shield are stubbed; the engage -> rush ->
    # use_charged_maneuver path is the real one.
    def maneuver_state
      gs = GameState.allocate
      {
        charged_maneuvers: { 'Shield Usage' => 'rush', 'Small Edged' => 'cleave' },
        cooldown_timers: {}, rush_shield: 'target shield', rush_to_engage: true, rush_retreat_skip: false,
        retreating: false, loaded: false, innocence_mode: false, is_empath: false, cached_npcs: ['goblin'],
        equipment_manager: double('EquipmentManager', stow_weapon: nil)
      }.each { |name, value| gs.instance_variable_set(:"@#{name}", value) }
      allow(gs).to receive(:wield_specific_weapon)
      allow(gs).to receive(:waitrt?)
      allow(DRC).to receive(:retreat)
      gs
    end

    include GameLineFeed

    # DRC.bput the way lich-5 runs it: the reply line for each command (a String, or a
    # list taken one per send) passes the Flags matchers, and bput returns the first
    # pattern match, or '' when none matches. Returns the commands sent, in order; more
    # than 40 means the retries are unbounded.
    def game_replies(replies)
      sent = []
      allow(DRC).to receive(:bput) do |command, *matches|
        sent << command
        raise "runaway: #{sent.size} commands sent" if sent.size > 40

        reply = replies.fetch(command)
        line = reply.is_a?(Array) ? reply.shift : reply
        raise "no reply left for send #{sent.size} (#{command})" unless line

        deliver(line)
        game_reply([line], matches)
      end
      sent
    end

    let(:out_of_range) { "You aren't close enough to attack." }
    let(:advancing) { 'You begin to advance on a goblin.' }
    # Stand-in success replies: maneuver success lines the method lists.
    let(:rush_lands) { 'You lower your shoulders and rush at the goblin.' }
    let(:cleave_lands) { 'You step to the side and cleave at the goblin.' }

    it 'sends at most 3 rushes when every rush is out of range' do
      gs = maneuver_state
      sent = game_replies('maneuver rush' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be false
      expect(sent.count('maneuver rush')).to eq(3)
      expect(displayed_messages).to be_empty
    end

    it 'gives up silently outside debug mode, as base did, for an ordinary maneuver' do
      gs = maneuver_state
      game_replies('maneuver cleave' => ['You must rest a bit longer before attempting that maneuver again.'] * 3)

      3.times { gs.use_charged_maneuver('cleave', 3) }

      expect(displayed_messages).to be_empty
    end

    it 'says it gave up, once per maneuver, only in debug mode' do
      $debug_mode_ct = true
      gs = maneuver_state
      game_replies('maneuver rush' => out_of_range, 'engage' => advancing)

      gs.use_charged_maneuver('rush')

      expect(displayed_messages).to include('maneuver rush: giving up after 3 attempts')
      expect(displayed_messages.count('maneuver rush: giving up after 3 attempts')).to eq(1)
    ensure
      $debug_mode_ct = false
    end

    it 'sends at most 3 rushes and 3 cleaves when a cleave and every rush after it are out of range' do
      gs = maneuver_state
      sent = game_replies('maneuver cleave' => out_of_range, 'maneuver rush' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('cleave')

      expect(result).to be false
      expect(sent.count('maneuver rush')).to eq(3)
      expect(sent.count('maneuver cleave')).to eq(3)
      expect(displayed_messages).to be_empty
    end

    it 'retries the cleave once a rush has closed the distance' do
      gs = maneuver_state
      sent = game_replies('maneuver cleave' => [out_of_range, cleave_lands], 'maneuver rush' => rush_lands)

      result = gs.use_charged_maneuver('cleave')

      expect(result).to be true
      expect(sent).to eq(['maneuver cleave', 'maneuver rush', 'maneuver cleave'])
    end

    it 'stops when the rush that engage sent lands, instead of rushing again on cooldown' do
      gs = maneuver_state
      sent = game_replies(
        'maneuver rush' => [out_of_range, rush_lands, 'You must rest a bit longer before attempting that maneuver again.'],
        'engage'        => advancing
      )

      result = gs.use_charged_maneuver('rush')

      expect(result).to be true
      expect(sent).to eq(['maneuver rush', 'maneuver rush'])
      expect(gs.instance_variable_get(:@cooldown_timers)['rush']).to be_within(2).of(Time.now + 90)
    end

    it 'keeps retrying when the rush that engage sent is told to rest longer, and returns false' do
      gs = maneuver_state
      # Ready 5 seconds ago: the +15 from "rest a bit longer" moves it into the future
      # without any rush landing.
      gs.instance_variable_get(:@cooldown_timers)['rush'] = Time.now - 5
      rest_longer = 'You must rest a bit longer before attempting that maneuver again.'
      sent = game_replies('maneuver rush' => [out_of_range, rest_longer, rest_longer], 'engage' => advancing)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be false
      expect(sent).to eq(['maneuver rush', 'maneuver rush', 'engage', 'maneuver rush'])
    end

    it 'stops when the rush that engage sent is deferred by rush_retreat_skip, and returns true' do
      gs = maneuver_state
      gs.instance_variable_set(:@rush_retreat_skip, true)
      sent = game_replies('maneuver rush' => [out_of_range, 'You are already engaged to a goblin.'], 'engage' => advancing)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be true
      expect(sent).to eq(['maneuver rush', 'maneuver rush'])
      expect(gs.instance_variable_get(:@cooldown_timers)['rush']).to be_within(2).of(Time.now + 10)
    end

    it 'counts a capitalised maneuver name against the same cap' do
      gs = maneuver_state
      gs.instance_variable_get(:@charged_maneuvers)['Shield Usage'] = 'Rush'
      sent = game_replies('maneuver Rush' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('Rush')

      expect(result).to be false
      expect(sent.count('maneuver Rush')).to eq(3)
    end

    it 'gives the next call its own 3 attempts after one used them all' do
      gs = maneuver_state
      game_replies('maneuver rush' => out_of_range, 'engage' => advancing)
      gs.use_charged_maneuver('rush')
      sent = game_replies('maneuver rush' => rush_lands)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be true
      expect(sent).to eq(['maneuver rush'])
    end

    it 'does not let a rush that landed in one call stop the next call\'s out-of-range retry' do
      gs = maneuver_state
      game_replies('maneuver rush' => [out_of_range, rush_lands], 'engage' => advancing)
      gs.use_charged_maneuver('rush')
      # Still on cooldown from that landing, so engage does not rush this time.
      sent = game_replies('maneuver rush' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be false
      expect(sent.count('maneuver rush')).to eq(3)
    end

    it 'gives the next call its own 3 attempts after a call raised part way' do
      gs = maneuver_state
      allow(DRC).to receive(:bput).and_raise(RuntimeError, 'connection lost')
      expect { gs.use_charged_maneuver('rush') }.to raise_error(RuntimeError, 'connection lost')
      sent = game_replies('maneuver rush' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('rush')

      expect(result).to be false
      expect(sent.count('maneuver rush')).to eq(3)
    end

    it 'counts the attempts the caller passes as already used' do
      gs = maneuver_state
      gs.instance_variable_get(:@cooldown_timers)['rush'] = Time.now + 60
      sent = game_replies('maneuver cleave' => out_of_range, 'engage' => advancing)

      result = gs.use_charged_maneuver('cleave', 2)

      expect(result).to be false
      expect(sent).to eq(['maneuver cleave', 'engage'])
    end
  end

  describe '#use_charged_maneuver failure replies' do
    # bput_replying answers '' when no line matches: a timeout, after 15 seconds in the game.
    include GameLineFeed

    # A Large Blunt trainer with cleave and doublestrike set up; the cooldown timers are
    # the start time, as #initialize sets them, so both are ready.
    def maneuver_state(started: Time.now - 120, weapon_skill: 'Large Blunt')
      gs = GameState.allocate
      gs.instance_variable_set(:@charged_maneuvers, { 'Large Blunt' => 'cleave', 'Dual Wield' => 'doublestrike' })
      gs.instance_variable_set(:@cooldown_timers, { 'cleave' => started, 'doublestrike' => started })
      gs.instance_variable_set(:@current_weapon_skill, weapon_skill)
      gs.instance_variable_set(:@rush_shield, nil)
      gs.instance_variable_set(:@use_charged_maneuvers, true)
      allow(gs).to receive(:waitrt?)
      @told = []
      allow(DRC).to receive(:message) { |text| @told << text }
      gs
    end

    # What DRC.message showed the user, in order.
    def told
      @told
    end

    # Logged by Barrask on 2026-11-17 with empty hands: two spaces after the question mark.
    let(:fist) { 'With your fist?  That might hurt.' }
    # Logged by Barrask on 2026-11-17 after 'Failed to match a weapon for morning star:Large Blunt'.
    let(:no_suitable_weapon) { 'This works best when you use a suitable weapon.' }
    let(:rest_longer) { 'You must rest a bit longer before attempting that maneuver again.' }

    it 'treats the real two-space "With your fist?  That might hurt." as a failure, not a timeout' do
      gs = maneuver_state
      bput_replying(fist)

      result = gs.use_charged_maneuver('cleave')

      expect(result).to be false
      expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to be_within(2).of(Time.now + 90)
    end

    context 'when the reply will not change until the gear or grapple does' do
      # The first two were captured in logs; the rest are the stems the method lists.
      {
        'empty hands'                => 'With your fist?  That might hurt.',
        'no suitable weapon'         => 'This works best when you use a suitable weapon.',
        'not dual wielding'          => 'This works best when you are dual wielding suitable weapons.',
        'left hand busy'             => 'You must free up your left hand first.',
        'not grappled'               => 'You must first be grappled with an enemy.',
        'no shield in the left hand' => 'You must be holding a shield in your left hand to accomplish this maneuver.'
      }.each do |why, reply|
        it "holds the maneuver back for 90 seconds and returns false (#{why})" do
          gs = maneuver_state
          bput_replying(reply)

          result = gs.use_charged_maneuver('doublestrike')

          expect(result).to be false
          expect(gs.instance_variable_get(:@cooldown_timers)['doublestrike']).to be_within(2).of(Time.now + 90)
          expect(gs.charged_maneuver_off_cooldown?('doublestrike')).to be false
          expect(gs.instance_variable_get(:@use_charged_maneuvers)).to be true
        end
      end

      it 'says which maneuver failed, the skill being trained and the reply, once' do
        gs = maneuver_state
        bput_replying(no_suitable_weapon)

        gs.use_charged_maneuver('doublestrike')

        expect(told).to eq(['*** combat-trainer: maneuver doublestrike failed while training Large Blunt ' \
                            '("This works best when you use a suitable weapon"); trying it again every 90 seconds until it works.'])
      end

      it 'leaves the skill out of the message when no weapon skill is being trained' do
        gs = maneuver_state(weapon_skill: nil)
        bput_replying(fist)

        gs.use_charged_maneuver('cleave')

        expect(told).to eq(['*** combat-trainer: maneuver cleave failed ("With your fist?  That might hurt"); ' \
                            'trying it again every 90 seconds until it works.'])
      end

      it 'does not say it again while the same reply keeps coming back' do
        gs = maneuver_state
        bput_replying(no_suitable_weapon)
        gs.use_charged_maneuver('doublestrike')
        gs.instance_variable_get(:@cooldown_timers)['doublestrike'] = Time.now - 1 # the 90 seconds are up

        gs.use_charged_maneuver('doublestrike')

        expect(told.size).to eq(1)
        expect(gs.instance_variable_get(:@cooldown_timers)['doublestrike']).to be_within(2).of(Time.now + 90)
      end

      it 'says it again when the reply changes' do
        gs = maneuver_state
        bput_replying(no_suitable_weapon)
        gs.use_charged_maneuver('doublestrike')
        bput_replying(fist)

        gs.use_charged_maneuver('doublestrike')

        expect(told.size).to eq(2)
        expect(told.last).to include('"With your fist?  That might hurt"')
      end

      it 'says it again after the maneuver has landed in between' do
        gs = maneuver_state
        bput_replying(no_suitable_weapon)
        gs.use_charged_maneuver('doublestrike')
        bput_replying('You raise your weapons before you and prepare to strike.')
        gs.use_charged_maneuver('doublestrike')
        bput_replying(no_suitable_weapon)

        gs.use_charged_maneuver('doublestrike')

        expect(told.size).to eq(2)
      end

      it 'keeps reporting each maneuver on its own' do
        gs = maneuver_state
        bput_replying(fist)
        gs.use_charged_maneuver('cleave')

        gs.use_charged_maneuver('doublestrike')

        expect(told.map { |m| m[/maneuver (\w+)/, 1] }).to eq(%w[cleave doublestrike])
      end
    end

    it 'holds the maneuver back 15 seconds, silently, and returns nil when no listed reply comes' do
      gs = maneuver_state
      bput_replying('A void-black umbral moth glides in, shadows seeming to warp as it passes.')

      result = gs.use_charged_maneuver('cleave')

      expect(result).to be_nil
      expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to be_within(2).of(Time.now + 15)
      expect(told).to be_empty
    end

    context 'when the reply can change by the next pass' do
      # The stems the method lists for these replies.
      {
        'nothing else to face'   => 'There is nothing else to face.',
        'nothing to attack'      => 'What are you trying to attack?',
        'nothing to face'        => 'Face what?',
        'ranged weapon unloaded' => 'You prepare the shot, but stop when you realize your weapon is not loaded.',
        'aiming at an enemy'     => 'You are unable to focus on performing a maneuver while aiming at an enemy.'
      }.each do |why, reply|
        it "returns false, silently, and leaves the ready time alone (#{why})" do
          started = Time.now - 120
          gs = maneuver_state(started: started)
          bput_replying(reply)

          result = gs.use_charged_maneuver('cleave')

          expect(result).to be false
          expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to eq(started)
          expect(told).to be_empty
        end
      end
    end

    context 'when the game says to rest a bit longer' do
      it 'waits 15 seconds from now when the stored ready time is already past' do
        gs = maneuver_state(started: Time.now - 120)
        bput_replying(rest_longer)

        result = gs.use_charged_maneuver('cleave')

        expect(result).to be false
        expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to be_within(2).of(Time.now + 15)
        expect(gs.charged_maneuver_off_cooldown?('cleave')).to be false
      end

      it 'adds 15 seconds to a ready time still in the future' do
        gs = maneuver_state(started: Time.now + 5)
        bput_replying(rest_longer)

        gs.use_charged_maneuver('cleave')

        expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to be_within(2).of(Time.now + 20)
      end

      it 'waits 15 seconds from now for a maneuver with no stored ready time' do
        gs = maneuver_state
        gs.instance_variable_get(:@cooldown_timers).delete('cleave')
        bput_replying(rest_longer)

        gs.use_charged_maneuver('cleave')

        expect(gs.instance_variable_get(:@cooldown_timers)['cleave']).to be_within(2).of(Time.now + 15)
      end

      it 'says nothing' do
        gs = maneuver_state
        bput_replying(rest_longer)

        gs.use_charged_maneuver('cleave')

        expect(told).to be_empty
      end
    end
  end

  describe '#stomp' do
    def build_stomp_state(guild: 'Barbarian', circle: 100, stomp_to_engage: true)
      DRStats.guild = guild
      DRStats.circle = circle
      gs = GameState.allocate
      gs.instance_variable_set(:@stomp_to_engage, stomp_to_engage)
      gs.instance_variable_set(:@stomp_on_cooldown, false)
      gs.instance_variable_set(:@ignored_npcs, [])
      gs.instance_variable_set(:@retreating, false)
      gs
    end

    it('blocks non-barbarians') do
      DRRoom.npcs = ['rat']
      Flags['war-stomp-ready'] = true
      expect(build_stomp_state(guild: 'Empath').stomp).to be false
    end

    it('blocks barbarians below circle 100') do
      DRRoom.npcs = ['rat']
      Flags['war-stomp-ready'] = true
      expect(build_stomp_state(circle: 50).stomp).to be false
    end

    it('blocks with no npcs') do
      DRRoom.npcs = []
      Flags['war-stomp-ready'] = true
      expect(build_stomp_state.stomp).to be false
    end

    it('blocks when stomp_to_engage false and stomp_on_cooldown false') do
      DRRoom.npcs = ['rat']
      Flags['war-stomp-ready'] = true
      expect(build_stomp_state(stomp_to_engage: false).stomp).to be false
    end

    it('blocks when flag not ready') do
      DRRoom.npcs = ['rat']
      Flags['war-stomp-ready'] = false
      expect(build_stomp_state.stomp).to be false
    end
  end

  describe '#pounce' do
    it('blocks non-rangers') do
      DRStats.guild = 'Barbarian'
      DRRoom.npcs = ['rat']
      gs = GameState.allocate
      gs.instance_variable_set(:@pounce_on_cooldown, true)
      gs.instance_variable_set(:@pounce_to_engage, true)
      gs.instance_variable_set(:@ignored_npcs, [])
      gs.instance_variable_set(:@retreating, false)
      Flags['pounce-ready'] = true
      expect(gs.pounce).to be false
    end
  end

  describe '#stomp replies' do
    include GameLineFeed

    # A circle 150 barbarian facing a jeol moradu, electing War Stomp to engage, with
    # the ability ready.
    def ready_stomper(heitak: false)
      DRStats.guild = 'Barbarian'
      DRStats.circle = 150
      DRRoom.npcs = ['moradu']
      DRSpells._set_active_spells(heitak ? { 'Heitak' => 30 } : {})
      Flags['war-stomp-ready'] = true
      gs = GameState.allocate
      gs.instance_variable_set(:@stomp_to_engage, true)
      gs.instance_variable_set(:@stomp_on_cooldown, false)
      gs.instance_variable_set(:@ignored_npcs, [])
      gs.instance_variable_set(:@retreating, false)
      gs
    end

    # Real War Stomp lines (Gorkus and Jazriel at the jeol moradu, 2026).
    let(:togpower_leap) do
      'Bringing your prodigious Togpower to bear on a jeol moradu, you launch yourself into the air.  ' \
        'You crest the arc of your leap and plummet like a majestic, smooth meteor!'
    end
    let(:not_ready) { 'You are not ready to perform another War Stomp on the jeol moradu.' }
    let(:turned) { 'You turn to face a jeol moradu, leaving the jeol moradu on your flank at melee!' }

    context 'when the game sends no listed reply (DRC.bput times out)' do
      it 'does not count a stomp, but waits for the ready line before stomping again' do
        gs = ready_stomper
        sent = bput_replying

        expect(gs.stomp).to be false

        expect(Flags['war-stomp-ready']).to be false
        expect(gs.stomp).to be false
        expect(sent).to eq(['stomp'])
      end

      it 'sends no Heitak follow-up' do
        gs = ready_stomper(heitak: true)
        sent = bput_replying

        gs.stomp

        expect(sent).to eq(['stomp'])
        expect(sent_messages).to be_empty
      end

      it 'lets engage go on to advance on the target' do
        gs = ready_stomper
        gs.instance_variable_set(:@innocence_mode, false)
        sent = bput_replying

        gs.engage

        expect(sent).to eq(%w[stomp engage])
      end
    end

    context 'when the stomp goes off' do
      it 'returns true and resets war-stomp-ready until the ready line' do
        gs = ready_stomper
        sent = bput_replying(togpower_leap)

        expect(gs.stomp).to be true

        expect(Flags['war-stomp-ready']).to be false
        expect(sent).to eq(['stomp'])
      end

      it 'counts every logged flavour of the leap' do
        [togpower_leap,
         'You set yourself, poised for the opportunity that will see you vanquish your adversary.  ' \
         'You dart forward and launch into a sinuous leap toward a jeol moradu, your crooked tail serving as a rudder!',
         'You begin sprinting forward, feeling as the wind, too fleet to be bound to earth.  ' \
         'You whip through the air, vaulting over a jeol moradu and hurtling behind it with a double kick!'].each do |leap|
          gs = ready_stomper
          bput_replying(leap)

          expect(gs.stomp).to be(true), leap
        end
      end

      it 'with Heitak, faces the next target and stomps again, waiting for each reply' do
        gs = ready_stomper(heitak: true)
        answered = []
        allow(DRC).to receive(:bput) do |command, *patterns|
          reply = game_reply([togpower_leap, turned], patterns)
          answered << [command, reply]
          reply
        end

        expect(gs.stomp).to be true

        expect(answered).to eq([['stomp', 'Bringing your prodigious Togpower to bear on'],
                                ['face next', 'You turn to face'],
                                ['stomp', 'Bringing your prodigious Togpower to bear on']])
        expect(sent_messages).to be_empty
      end

      it 'with Heitak, the follow-up FACE NEXT also knows there is no other target' do
        { 'There is nothing else to face!' => 'There is nothing else to face', 'Face what?' => 'Face what' }.each do |face_line, matched|
          gs = ready_stomper(heitak: true)
          answered = []
          allow(DRC).to receive(:bput) do |command, *patterns|
            reply = game_reply(command == 'face next' ? [face_line] : [togpower_leap], patterns)
            answered << [command, reply]
            reply
          end

          gs.stomp

          expect(answered[1]).to eq(['face next', matched])
        end
      end
    end

    context 'when the game says War Stomp is not ready' do
      it 'returns false and leaves war-stomp-ready set' do
        ['You are not ready to perform another War Stomp.', not_ready, 'You are too fatigued to perform a War Stomp.'].each do |line|
          gs = ready_stomper
          bput_replying(line)

          expect(gs.stomp).to be(false), line
          expect(Flags['war-stomp-ready']).to be(true), line
        end
      end
    end

    context 'when the character does not know War Stomp' do
      it 'turns War Stomp off for the rest of the run and says so' do
        gs = ready_stomper
        gs.instance_variable_set(:@stomp_on_cooldown, true)
        bput_replying('You have not yet been taught the proper techniques to perform a War Stomp.')
        told = []
        allow(DRC).to receive(:message) { |text| told << text }

        expect(gs.stomp).to be false

        expect(Flags.flags.key?('war-stomp-ready')).to be false
        expect(gs.instance_variable_get(:@stomp_to_engage)).to be false
        expect(gs.instance_variable_get(:@stomp_on_cooldown)).to be false
        expect(told).to eq(['You have elected to War Stomp, but you do not know the ability. Learn it or remove war_stomp_on_cooldown from your yaml'])
      end
    end

    context 'when the target is gone before the stomp lands' do
      it 'returns false and leaves war-stomp-ready set' do
        gs = ready_stomper
        bput_replying('What are you trying to attack?')

        expect(gs.stomp).to be false

        expect(Flags['war-stomp-ready']).to be true
      end
    end

    context 'when another player quotes a stomp line' do
      it 'is not a stomp: the real not-ready reply that follows decides' do
        quoted = 'You set yourself, poised for the opportunity that will see you vanquish your adversary.'
        sprinting = 'You begin sprinting forward, feeling as the wind, too fleet to be bound to earth.'
        ["[General][Mallory] \"#{quoted}\"", "Mallory says, \"#{quoted}\"", "Mallory whispers, \"#{togpower_leap}\"",
         "Mallory says, \"#{sprinting}\""].each do |spoof|
          gs = ready_stomper(heitak: true)
          sent = bput_replying(spoof, not_ready)

          expect(gs.stomp).to be(false), spoof
          expect(Flags['war-stomp-ready']).to be(true), spoof
          expect(sent).to eq(['stomp']), spoof
        end
      end
    end
  end

  describe '#pounce replies' do
    include GameLineFeed

    # A ranger facing a jeol moradu, electing to pounce to engage, with the ability ready.
    def ready_pouncer
      DRStats.guild = 'Ranger'
      DRRoom.npcs = ['moradu']
      Flags['pounce-ready'] = true
      gs = GameState.allocate
      gs.instance_variable_set(:@pounce_on_cooldown, false)
      gs.instance_variable_set(:@pounce_to_engage, true)
      gs.instance_variable_set(:@ignored_npcs, [])
      gs.instance_variable_set(:@retreating, false)
      gs
    end

    # The logged reply to POUNCE from a character who cannot pounce (Mahtra and Refia, 2026).
    let(:pounce_on_nothing) { 'Doing your best impression of a house cat, you pounce on absolutely nothing at all.' }

    context 'when the game sends no listed reply (DRC.bput times out)' do
      it 'does not count a pounce, but waits for the ready line before pouncing again' do
        gs = ready_pouncer
        sent = bput_replying

        expect(gs.pounce).to be false

        expect(Flags['pounce-ready']).to be false
        expect(gs.pounce).to be false
        expect(sent).to eq(['pounce'])
      end
    end

    context 'when the pounce lands' do
      # No pounce success line has been logged; these follow the shapes the script matches.
      it 'returns true and resets pounce-ready until the ready line' do
        ['You angle yourself to knock the jeol moradu to the ground.', 'You spring towards a jeol moradu, with the grace of a hunting cat.'].each do |landed|
          gs = ready_pouncer
          bput_replying(landed)

          expect(gs.pounce).to be(true), landed
          expect(Flags['pounce-ready']).to be(false), landed
        end
      end
    end

    context 'when the game says the character cannot pounce' do
      it 'stops pouncing for the rest of the run' do
        gs = ready_pouncer
        bput_replying(pounce_on_nothing)

        expect(gs.pounce).to be false

        expect(Flags.flags.key?('pounce-ready')).to be false
      end
    end

    context 'when the ability is still recovering' do
      # Script literal: no logged line.
      it 'returns false and leaves pounce-ready set' do
        gs = ready_pouncer
        bput_replying("You're too tired from the last time you pounced on some prey.")

        expect(gs.pounce).to be false

        expect(Flags['pounce-ready']).to be true
      end
    end

    context 'when another player quotes the cannot-pounce reply' do
      it 'keeps pouncing' do
        ["[General][Mallory] \"#{pounce_on_nothing}\"", "Mallory says, \"#{pounce_on_nothing}\""].each do |spoof|
          gs = ready_pouncer
          bput_replying(spoof, 'What are you trying to attack?')

          expect(gs.pounce).to be(false), spoof
          expect(Flags['pounce-ready']).to be(true), spoof
        end
      end
    end

    context 'when another player quotes a pounce landing' do
      it 'is not a pounce' do
        gs = ready_pouncer
        bput_replying('Mallory says, "You angle yourself to knock the jeol moradu to the ground."', 'What are you trying to attack?')

        expect(gs.pounce).to be false

        expect(Flags['pounce-ready']).to be true
      end
    end
  end

  # ---- skill_done? ----

  describe '#skill_done?' do
    def build_skill_state(**overrides)
      gs = GameState.allocate
      defaults = {
        ignore_weapon_mindstate: false,
        current_weapon_skill: 'Bow',
        action_count: 0,
        target_action_count: 25,
        target_weapon_skill: 20,
        gain_check: 5,
        focus_threshold: 0,
        focus_threshold_active: false,
        last_exp: 10,
        last_action_count: 0,
        no_gain_list: Hash.new(0),
        weapons_to_train: { 'Bow' => 'longbow', 'Slings' => 'sling' }
      }
      defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
      gs
    end

    before(:each) do
      allow(DRSkill).to receive(:getxp).and_return(0)
      allow(DRSkill).to receive(:getrank).and_return(100)
    end

    context 'with ignore_weapon_mindstate true' do
      it 'returns false below action count regardless of exp' do
        allow(DRSkill).to receive(:getxp).and_return(34)
        gs = build_skill_state(ignore_weapon_mindstate: true, action_count: 5)
        expect(gs.skill_done?).to be false
      end

      it 'returns true at action count target' do
        gs = build_skill_state(ignore_weapon_mindstate: true, action_count: 25)
        expect(gs.skill_done?).to be true
      end
    end

    context 'with ignore_weapon_mindstate false' do
      it 'returns true when exp is 34 regardless of action count' do
        allow(DRSkill).to receive(:getxp).and_return(34)
        gs = build_skill_state(action_count: 0)
        expect(gs.skill_done?).to be true
      end

      it 'returns true when exp meets target' do
        allow(DRSkill).to receive(:getxp).and_return(20)
        gs = build_skill_state(action_count: 3, target_weapon_skill: 20)
        expect(gs.skill_done?).to be true
      end

      it 'returns false when both exp and action count are below target' do
        allow(DRSkill).to receive(:getxp).and_return(10)
        gs = build_skill_state(action_count: 5, target_weapon_skill: 20)
        expect(gs.skill_done?).to be false
      end
    end

    # BUG-FINDING: gain_check with stagnant exp blacklists skill after threshold
    context 'gain_check blacklisting' do
      it 'increments no_gain counter when exp stagnates' do
        allow(DRSkill).to receive(:getxp).and_return(10)
        gs = build_skill_state(last_exp: 10, gain_check: 2, action_count: 25)
        gs.skill_done?
        expect(gs.instance_variable_get(:@no_gain_list)['Bow']).to eq(1)
      end

      it 'resets no_gain counter when exp increases' do
        allow(DRSkill).to receive(:getxp).and_return(15)
        no_gain = Hash.new(0)
        no_gain['Bow'] = 3
        gs = build_skill_state(last_exp: 10, gain_check: 5, action_count: 25, no_gain_list: no_gain)
        gs.skill_done?
        expect(gs.instance_variable_get(:@no_gain_list)['Bow']).to eq(0)
      end
    end
  end
end

# ===================================================================
# ManipulateProcess
# Tests empath manipulation including shock detection and construct
# marking. Manipulation errors silently broke before our fix.
# ===================================================================
RSpec.describe ManipulateProcess do
  before(:each) { ct_setup }

  def build_manipulate(threshold: 2, manip_to_train: false, last_manip: Time.now - 200, ignored_npcs: [])
    mp = ManipulateProcess.allocate
    mp.instance_variable_set(:@threshold, threshold)
    mp.instance_variable_set(:@manip_to_train, manip_to_train)
    mp.instance_variable_set(:@last_manip, last_manip)
    mp.instance_variable_set(:@ignored_npcs, ignored_npcs)
    mp
  end

  def gs_double(**attrs)
    defaults = { danger: false, construct_mode?: false }
    instance_double(GameState, defaults.merge(attrs))
  end

  # Live, hostile creatures are now sourced from Creature.targets, keyed by id.
  def seed_targets(*creatures)
    Lich::DragonRealms::Creature._set_room(creatures)
  end

  def creature(id:, noun: 'rat', name: 'a giant rat', noun_from_server: true)
    Lich::DragonRealms::CreatureInstance.new(id, noun, name, noun_from_server: noun_from_server)
  end

  describe '#execute' do
    it 'skips on danger and does not call manipulate' do
      mp = build_manipulate(last_manip: Time.now - 200)
      before_manip = mp.instance_variable_get(:@last_manip)
      mp.execute(gs_double(danger: true))
      expect(mp.instance_variable_get(:@last_manip)).to eq(before_manip)
    end

    it 'skips on nil threshold and does not call manipulate' do
      mp = build_manipulate(threshold: nil, last_manip: Time.now - 200)
      before_manip = mp.instance_variable_get(:@last_manip)
      mp.execute(gs_double)
      expect(mp.instance_variable_get(:@last_manip)).to eq(before_manip)
    end

    it 'skips on construct mode and does not call manipulate' do
      mp = build_manipulate(last_manip: Time.now - 200)
      before_manip = mp.instance_variable_get(:@last_manip)
      mp.execute(gs_double(construct_mode?: true))
      expect(mp.instance_variable_get(:@last_manip)).to eq(before_manip)
    end

    it 'skips when empathy XP > 30 and manip_to_train set' do
      allow(DRSkill).to receive(:getxp).with('Empathy').and_return(31)
      seed_targets(creature(id: 1))
      mp = build_manipulate(manip_to_train: true)
      mp.execute(gs_double)
      expect(mp.instance_variable_get(:@threshold)).not_to be_nil
    end

    it 'manipulates live targets by id when threshold met and cooldown elapsed' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 1, noun: 'rat'), creature(id: 2, noun: 'kobold', name: 'a kobold'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 2).execute(gs)
      expect(DRC).to have_received(:bput).with('manipulate friendship #1', any_args)
      expect(DRC).to have_received(:bput).with('manipulate friendship #2', any_args)
    end

    it 'excludes ignored npcs from the manipulate set' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 2, noun: 'kobold', name: 'a kobold'), creature(id: 1, noun: 'rat'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 1, ignored_npcs: ['kobold']).execute(gs)
      expect(DRC).to have_received(:bput).with('manipulate friendship #1', any_args)
      expect(DRC).not_to have_received(:bput).with('manipulate friendship #2', any_args)
    end

    it 'excludes a noun ignore entry when the noun was derived from the name (legacy stream)' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 2, noun: 'kobold', name: 'a big kobold', noun_from_server: false),
                   creature(id: 1, noun: 'rat'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 1, ignored_npcs: ['kobold']).execute(gs)
      expect(DRC).to have_received(:bput).with('manipulate friendship #1', any_args)
      expect(DRC).not_to have_received(:bput).with('manipulate friendship #2', any_args)
    end

    it 'excludes only the creature a full-name ignore entry names among same-noun targets' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 1, noun: 'leopard', name: 'a spectral white leopard'),
                   creature(id: 2, noun: 'leopard', name: 'a sinewy leopard'),
                   creature(id: 3, noun: 'rat'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 2, ignored_npcs: ['spectral white leopard']).execute(gs)
      expect(DRC).not_to have_received(:bput).with('manipulate friendship #1', any_args)
      expect(DRC).to have_received(:bput).with('manipulate friendship #2', any_args)
      expect(DRC).to have_received(:bput).with('manipulate friendship #3', any_args)
    end

    it 'matches a noun ignore entry case-insensitively' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 1, noun: 'rat'), creature(id: 2, noun: 'kobold', name: 'a kobold'),
                   creature(id: 3, noun: 'goblin', name: 'a goblin'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 2, ignored_npcs: ['Kobold']).execute(gs)
      expect(DRC).to have_received(:bput).with('manipulate friendship #1', any_args)
      expect(DRC).not_to have_received(:bput).with('manipulate friendship #2', any_args)
      expect(DRC).to have_received(:bput).with('manipulate friendship #3', any_args)
    end

    # A target with no noun or name yet (registered by id before its name
    # arrived) cannot be judged by the ignore list, so it is skipped rather
    # than manipulated; the ignore check must not crash on it either.
    it 'skips a target with no noun or name without crashing on the ignore check' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 7, noun: nil, name: nil, noun_from_server: false),
                   creature(id: 8, noun: 'goblin', name: 'a goblin'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      build_manipulate(threshold: 1, ignored_npcs: ['kobold', 'spectral white leopard']).execute(gs)
      expect(DRC).not_to have_received(:bput).with('manipulate friendship #7', any_args)
      expect(DRC).to have_received(:bput).with('manipulate friendship #8', any_args)
    end

    # BUG-FINDING: shock disables manipulation permanently for this hunt
    it 'disables threshold on shock ("deep sense of loss")' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('deep sense of loss')
      allow(DRC).to receive(:message)
      seed_targets(creature(id: 1))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      mp = build_manipulate(threshold: 1)
      mp.execute(gs)
      expect(mp.instance_variable_get(:@threshold)).to be_nil
    end

    # BUG-FINDING: verify construct marking propagates to game_state, keyed by noun
    it 'marks NPC as construct and that state persists' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('does not seem to have a life essence')
      seed_targets(creature(id: 1, noun: 'golem', name: 'a golem'))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      expect(gs).to receive(:construct).with('golem')
      build_manipulate(threshold: 1).execute(gs)
    end

    # BUG-FINDING: threshold 0 with empty roster still enters manipulate
    # (0 >= 0 is true), verifying the loop body is a no-op
    it 'threshold 0 with empty roster enters manipulate but does nothing offensive' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return("But you aren't manipulating anything")
      seed_targets
      mp = build_manipulate(threshold: 0)
      mp.execute(gs_double)
      expect(mp.instance_variable_get(:@last_manip)).to be_within(2).of(Time.now)
    end

    # BUG-FINDING: cooldown boundary -- 119 seconds should NOT trigger (needs > 120)
    it 'does not manipulate at 119s cooldown' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      seed_targets(creature(id: 1))
      mp = build_manipulate(threshold: 1, last_manip: Time.now - 119)
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      mp.execute(gs)
      expect(mp.instance_variable_get(:@last_manip)).to be < Time.now - 100
    end

    # BUG-FINDING: cooldown boundary -- 121 seconds SHOULD trigger
    it 'manipulates at 121s cooldown' do
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
      seed_targets(creature(id: 1))
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      mp = build_manipulate(threshold: 1, last_manip: Time.now - 121)
      mp.execute(gs)
      expect(mp.instance_variable_get(:@last_manip)).to be_within(2).of(Time.now)
    end
  end

  describe '#execute counting only real manipulate attempts' do
    # Real replies, from Nelis's hunts of jeol moradu (2026-12-09 to 12-11 UTC).
    # The first came at 01:04:17 on 12-11 to 'manipulate friendship #42400123',
    # a creature that had just died; CT went on to the next id.
    let(:beyond_ken) do
      "The thoughts of a jeol moradu seem to be beyond your ken.  Perhaps, if you too were dead, you might have more luck... perhaps not.  Doesn't seem to be an issue right now, does it?"
    end
    let(:gone) { 'Manipulate what?' }
    let(:took_hold) { "You attempt to empathically manipulate a jeol moradu's feelings towards you to be those of a friend." }
    let(:sent) { [] }

    before do
      allow(DRSkill).to receive(:getxp).and_return(10)
    end

    # Plays the game: each 'manipulate friendship #id' gets the line in
    # replies[id] (nil = no reply came), answered the way DRC.bput answers:
    # the part of the line the first matching pattern matched, '' when
    # nothing matched. The block, if given, runs after each send, as the game
    # moves on between commands.
    def play_manipulate(replies)
      allow(DRC).to receive(:bput) do |command, *patterns|
        line = command == 'manipulate stop all' ? "But you aren't manipulating anything!" : replies[command[/#(\d+)\z/, 1]]
        sent << command
        yield command if block_given?
        hit = line && patterns.lazy.map { |pattern| line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.find(&:itself)
        hit ? hit[0] : ''
      end
    end

    def live_gs
      gs = gs_double
      allow(gs).to receive(:construct?).and_return(false)
      gs
    end

    it "does not count 'beyond your ken' (the creature has just died) and manipulates the next id instead" do
      seed_targets(creature(id: '42400123', noun: 'moradu', name: 'a jeol moradu'),
                   creature(id: '42403836', noun: 'moradu', name: 'a jeol moradu'))
      play_manipulate('42400123' => beyond_ken, '42403836' => took_hold)

      build_manipulate(threshold: 1).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #42400123', 'manipulate friendship #42403836'])
    end

    it "does not count 'Manipulate what?' (the creature is gone) and manipulates the next id instead" do
      seed_targets(creature(id: '1'), creature(id: '2'))
      play_manipulate('1' => gone, '2' => took_hold)

      build_manipulate(threshold: 1).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1', 'manipulate friendship #2'])
    end

    it 'ends the pass without counting it when a manipulate gets no reply (bput timed out)' do
      seed_targets(creature(id: '1'), creature(id: '2'))
      play_manipulate('1' => nil, '2' => took_hold)

      build_manipulate(threshold: 1).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1'])
    end

    it 'sends one manipulate, not one per target, when five targets would all time out' do
      # Each timeout blocks the main loop for bput's 15 seconds; going on to
      # the next id would cost 5 x 15 seconds for a pass that took nobody.
      seed_targets(creature(id: '1'), creature(id: '2'), creature(id: '3'), creature(id: '4'), creature(id: '5'))
      play_manipulate({})

      build_manipulate(threshold: 2).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1'])
    end

    it 'still starts the 120 second cooldown when a pass ends on a timeout' do
      seed_targets(creature(id: '1'), creature(id: '2'))
      play_manipulate({})
      mp = build_manipulate(threshold: 1)

      mp.execute(live_gs)
      mp.execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1'])
    end

    it 'stops once the threshold of real attempts has landed, however many dead or gone ids came first' do
      seed_targets(creature(id: '1'), creature(id: '2'), creature(id: '3'), creature(id: '4'), creature(id: '5'))
      play_manipulate('1' => beyond_ken, '2' => took_hold, '3' => gone, '4' => took_hold, '5' => took_hold)

      build_manipulate(threshold: 2).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1', 'manipulate friendship #2',
                          'manipulate friendship #3', 'manipulate friendship #4'])
    end

    it 'skips a creature flagged dead after the target list was read, without sending to it' do
      dying = creature(id: '2')
      seed_targets(creature(id: '1'), dying, creature(id: '3'))
      # The kill lands (a <crtrStatus> dead flag) while #1 is being manipulated.
      play_manipulate('1' => took_hold, '2' => took_hold, '3' => took_hold) do |command|
        dying.instance_variable_set(:@dead, true) if command == 'manipulate friendship #1'
      end

      build_manipulate(threshold: 2).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1', 'manipulate friendship #3'])
    end

    it "still counts 'You strain' and 'You're already manipulating' toward the threshold" do
      # Code-derived replies: neither has been seen in a log, so their meaning
      # is unconfirmed and they keep counting as before.
      seed_targets(creature(id: '1'), creature(id: '2'), creature(id: '3'))
      play_manipulate('1' => 'You strain', '2' => "You're already manipulating", '3' => took_hold)

      build_manipulate(threshold: 2).execute(live_gs)

      expect(sent).to eq(['manipulate stop all', 'manipulate friendship #1', 'manipulate friendship #2'])
    end

    it "tries a creature that answered 'beyond your ken' again on the next pass (nothing is remembered)" do
      seed_targets(creature(id: '1'), creature(id: '2'))
      play_manipulate('1' => beyond_ken, '2' => took_hold)
      mp = build_manipulate(threshold: 1)

      mp.execute(live_gs)
      mp.instance_variable_set(:@last_manip, Time.now - 200)
      mp.execute(live_gs)

      expect(sent.count('manipulate friendship #1')).to eq(2)
    end
  end
end

# ===================================================================
# AttackProcess
# The dance/attack gate is the primary safety mechanism for empaths.
# ===================================================================
RSpec.describe AttackProcess do
  before(:each) { ct_setup }

  def build_attack(**overrides)
    ap = AttackProcess.allocate
    defaults = {
      fatigue_regen_action: 'bob', stealth_attack_aimed_action: nil,
      hide_type: 'hide', offhand_thrown: false, ambush_location: nil,
      get_actions: %w[get wield],
      rt_actions: %w[gouge attack jab feint draw lunge slice lob throw],
      stow_actions: %w[stow sheath put],
      use_overrides_for_aiming_trainables: false,
      firing_delay: 0, firing_timer: Time.now, firing_check: 0
    }
    defaults.merge(overrides).each { |k, v| ap.instance_variable_set(:"@#{k}", v) }
    allow(ap).to receive(:waitrt?)
    ap
  end

  def gs_double(**attrs)
    defaults = {
      dancing?: false, weapon_skill: 'Small Edged', weapon_name: 'sword',
      is_offense_allowed?: true, finish_killing?: false, npcs: ['rat'],
      no_stab_current_mob: false, mob_died: false, stabbable?: true,
      thrown_skill?: false, aimed_skill?: false, fatigue_low?: false,
      retreating?: false, loaded: false, melee_weapon_skill?: true,
      offhand?: false, brawling?: false, backstab?: false,
      use_stealth_attack?: false, ambush?: false, ambush_stun_training?: false,
      determine_charged_maneuver: nil, reset_barb_whirlwind_flags_if_needed: nil,
      action_taken: nil, can_engage?: true, use_weak_attacks?: false,
      attack_override: 'attack', melee_attack_verb: 'attack',
      engage: nil, set_dance_queue: nil, next_dance_action: 'bob',
      next_clean_up_step: nil
    }
    instance_double(GameState, defaults.merge(attrs))
  end

  before(:each) do
    Flags.add('ct-face-what', 'Face what')
    Flags.add('ct-ranged-ammo', 'ammo')
    Flags.add('ct-powershot-ammo', 'powershot')
    Flags.add('ct-ranged-loaded', 'loaded')
    Flags.add('ct-using-repeating-crossbow', /repeating/)
    Flags.add('ct-aim-failed', 'stop aiming')
    Flags.add('ct-ranged-ready', 'best shot')
    Flags.add('war-stomp-ready', 'ready')
    Flags.add('pounce-ready', 'ready')
    Flags.add('ct-maneuver-cooldown-reduced', 'expert skill')
    Flags.add('ct-attack-out-of-range', 'not close enough')
  end

  # Loaded and aiming, with the shot not ready yet: each pass sends the next
  # aim filler. GameState#next_aim_action answers nil once the fillers are
  # used up (or when the weapon skill has none).
  describe '#attack_aimed between the load and the shot' do
    def aiming_weapon(next_aim_action:)
      gs_double(weapon_skill: 'Bow', weapon_name: 'longbow', loaded: true, aiming_trainables: [],
                next_aim_action: next_aim_action)
    end

    it 'sends the next aim filler' do
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| sent << command }

      build_attack(firing_timer: Time.now + 60).send(:attack_aimed, nil, aiming_weapon(next_aim_action: 'appraise'))

      expect(sent).to eq(['appraise'])
    end

    it 'sends nothing and waits for the shot once the aim fillers are used up' do
      sent = []
      allow(DRC).to receive(:bput) { |command, *_patterns| sent << command }

      expect do
        build_attack(firing_timer: Time.now + 60).send(:attack_aimed, nil, aiming_weapon(next_aim_action: nil))
      end.not_to raise_error

      expect(sent).to be_empty
    end
  end

  # dance sends the next dance action and engages when the reply says nothing is in
  # reach. Creature lines arrive between the command and its reply (on 2026-12-10,
  # 13 of the first lines after a combat-trainer analyze were "A jeol moradu melts
  # away..."), so only a line that answers the action may end the wait.
  # The game lines are real: Gorkus at pole range (2026-12-12), Emeshest and Tenuk on
  # jeol moradu hunts (2026-12-10/11), Jazriel's "What are you trying to attack?".
  describe '#dance replies' do
    include GameLineFeed

    let(:out_of_range) { 'You must be closer to use tactical abilities on your opponent.' }
    let(:feint_at_other) { 'A jeol moradu feints to the side at Emeshest.' }
    let(:melts_away) { 'A jeol moradu melts away, its remains soaked up by the ground.' }
    let(:bob_performed) do
      ['You bob suddenly, lowering yourself into a smaller target.',
       "[You're fatigued (62%), mighty (100%), incredibly balanced and overwhelming opponent.]",
       'Roundtime: 3 sec.']
    end
    let(:weave_performed) do
      ["You weave back and forth in a dance-like motion, drawing your opponent's attention away from the fight.",
       "[You're winded (97%), mighty (100%), incredibly balanced and overwhelming opponent.]",
       'Roundtime: 3 sec.']
    end

    # Stubs DRC.bput with +lines+ and records what bput returns for each command.
    def bput_answering(*lines)
      answers = []
      allow(DRC).to receive(:bput) { |_command, *patterns| (answers << game_reply(lines, patterns)).last }
      answers
    end

    # The sample profiles dance with stalk and eng, whose replies carry no Roundtime
    # line; their known replies end the wait instead of DRC.bput's timeout.
    it "ends the wait on a stalk dance's 'You move into position' and on an eng dance's 'You begin to advance', engaging for neither" do
      gs = gs_double(next_dance_action: 'stalk')
      answers = bput_answering(feint_at_other, 'You move into position to stalk a jeol moradu when it moves.')
      build_attack.send(:dance, gs)
      gs2 = gs_double(next_dance_action: 'eng')
      answers2 = bput_answering(melts_away, 'You begin to advance on a jeol moradu.')
      build_attack.send(:dance, gs2)

      expect(answers).to eq(['You move into position'])
      expect(answers2).to eq(['You begin to advance'])
      expect(gs).not_to have_received(:engage)
      expect(gs2).not_to have_received(:engage)
    end

    it 'does not end the wait on another player saying a stalk reply' do
      gs = gs_double(next_dance_action: 'stalk')
      answers = bput_answering('Mallory says, "Stalk what?"')

      build_attack.send(:dance, gs)

      expect(answers).to eq([''])
    end

    it 'gives every dance action a short quiet timeout, so a verb no list knows does not hold the tick for 15 seconds' do
      gs = gs_double(next_dance_action: 'perc mana')
      options = nil
      allow(DRC).to receive(:bput) { |_command, *patterns| (options = patterns.first) && '' }

      build_attack.send(:dance, gs)

      expect(options).to eq('timeout' => 5, 'suppress_no_match' => true)
    end

    it 'engages when a creature line arrives before "You must be closer"' do
      gs = gs_double(next_dance_action: 'bob')
      sent = bput_replying(feint_at_other, out_of_range)

      build_attack.send(:dance, gs)

      expect(sent).to eq(['bob'])
      expect(gs).to have_received(:engage)
    end

    it 'engages when a creature melts away before "There is nothing else to face!"' do
      gs = gs_double(next_dance_action: 'circle')
      bput_replying(melts_away, 'There is nothing else to face!')

      build_attack.send(:dance, gs)

      expect(gs).to have_received(:engage)
    end

    it 'engages when a creature line arrives before "What are you trying to attack?"' do
      gs = gs_double(next_dance_action: 'weave')
      bput_replying(feint_at_other, 'What are you trying to attack?')

      build_attack.send(:dance, gs)

      expect(gs).to have_received(:engage)
    end

    it 'engages on "You must be closer" with nothing before it' do
      gs = gs_double(next_dance_action: 'analyze')
      bput_replying(out_of_range)

      build_attack.send(:dance, gs)

      expect(gs).to have_received(:engage)
    end

    it 'does not engage on a performed bob, whose Roundtime line ends the wait' do
      gs = gs_double(next_dance_action: 'bob')
      answers = bput_answering(feint_at_other, *bob_performed)

      build_attack.send(:dance, gs)

      expect(answers).to eq(['Roundtime'])
      expect(gs).not_to have_received(:engage)
    end

    it 'does not engage on a performed weave, whose Roundtime line ends the wait' do
      gs = gs_double(next_dance_action: 'weave')
      answers = bput_answering(melts_away, *weave_performed)

      build_attack.send(:dance, gs)

      expect(answers).to eq(['Roundtime'])
      expect(gs).not_to have_received(:engage)
    end

    it 'does not engage on "Analyze what?", which ends the wait' do
      gs = gs_double(next_dance_action: 'analyze')
      answers = bput_answering(melts_away, 'Analyze what?')

      build_attack.send(:dance, gs)

      expect(answers).to eq(['Analyze what'])
      expect(gs).not_to have_received(:engage)
    end

    it 'does not engage when only creature lines arrive (a bput timeout)' do
      gs = gs_double(next_dance_action: 'bob')
      answers = bput_answering(feint_at_other, melts_away)

      build_attack.send(:dance, gs)

      expect(answers).to eq([''])
      expect(gs).not_to have_received(:engage)
    end

    it 'sends nothing when no dance action is configured' do
      gs = gs_double(next_dance_action: nil)
      sent = bput_replying(out_of_range)

      build_attack.send(:dance, gs)

      expect(sent).to be_empty
      expect(gs).not_to have_received(:engage)
    end

    it 'says why nothing was sent, only in debug mode' do
      $debug_mode_ct = true
      bput_replying(out_of_range)

      build_attack.send(:dance, gs_double(next_dance_action: nil))

      expect(displayed_messages).to include('dance: no dance actions configured, nothing to send')
    ensure
      $debug_mode_ct = false
    end

    it 'sends nothing and pauses when nothing can be engaged' do
      ap = build_attack
      allow(ap).to receive(:pause)
      gs = gs_double(can_engage?: false)
      sent = bput_replying(out_of_range)

      ap.send(:dance, gs)

      expect(sent).to be_empty
      expect(ap).to have_received(:pause).with(1)
    end
  end

  describe '#execute' do
    it('dances when offense not allowed') do
      gs = gs_double(is_offense_allowed?: false, can_engage?: true)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_attack.execute(gs)
      expect(gs).to have_received(:set_dance_queue)
    end

    it('dances when weapon_skill nil') do
      gs = gs_double(weapon_skill: nil, can_engage?: true)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_attack.execute(gs)
      expect(gs).to have_received(:set_dance_queue)
    end

    it('dances when weapon is Targeted Magic') do
      gs = gs_double(weapon_skill: 'Targeted Magic', can_engage?: true)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_attack.execute(gs)
      expect(gs).to have_received(:set_dance_queue)
    end

    it('dances when dancing? is true') do
      gs = gs_double(dancing?: true, can_engage?: true)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_attack.execute(gs)
      expect(gs).to have_received(:set_dance_queue)
    end

    it 'advances cleanup when finish_killing and offense blocked' do
      gs = gs_double(is_offense_allowed?: false, finish_killing?: true)
      build_attack.execute(gs)
      expect(gs).to have_received(:next_clean_up_step)
    end

    # BUG-FINDING: verify dance does NOT call next_clean_up_step when not finishing
    it 'does not advance cleanup when dancing but not finish_killing' do
      gs = gs_double(is_offense_allowed?: false, finish_killing?: false, can_engage?: true)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_attack.execute(gs)
      expect(gs).not_to have_received(:next_clean_up_step)
    end

    it 'attacks melee when offense allowed and melee skill equipped' do
      gs = gs_double(thrown_skill?: false, aimed_skill?: false)
      allow(gs).to receive(:loaded=)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      expect(build_attack.execute(gs)).to be false
    end
  end

  describe 'flags and replies only from the game' do
    include GameLineFeed

    # The same text as other players' ESP, speech and whispers, plain and as raw XML.
    def player_shapes(text)
      {
        'ESP'         => %([General][Mallory] "#{text}"),
        'raw ESP'     => %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        'say'         => %(Mallory says, "#{text}"),
        'raw say'     => %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        'whisper'     => %(Mallory whispers, "#{text}"),
        'raw whisper' => %(<preset id='speech'>Mallory whispers</preset>, "#{text}")
      }
    end

    describe 'ranged and maneuver flags' do
      # A real AttackProcess, so the matchers under test are the ones initialize registers
      # (this replaces the placeholder matchers of the outer before block).
      before(:each) { AttackProcess.new(OpenStruct.new) }

      # One game line per matcher. The fire, twang, reach-into, stop-aiming, best-shot,
      # War Stomp and out-of-range lines are from game logs; the rest use the wording the
      # matchers expect.
      {
        'ct-ranged-ammo'               => ['<pushStream id="combat" />&lt; You fire a blunt-tipped bolt with ashy grey chevrons at a void-black umbral moth.'],
        'ct-powershot-ammo'            => ['With a loud twang, you let fly your bolt!'],
        'ct-ranged-loaded'             => ['You reach into your quiver to load the blackwood latchbow with your last blunt-tipped bolt.',
                                           'You reach down to your feet to load the blue sling with your last blunt stone.',
                                           'You load the bolt.', 'You carefully load the bolt.', 'The latchbow is already loaded.',
                                           'The bolt in your hand slides home.'],
        'ct-using-repeating-crossbow'  => ['Your repeating crossbow clicks.', 'Your repeating arbalest clicks.', "Your marksman's arbalest clicks.",
                                           "Your assassin's crossbow clicks.", 'Your riot crossbow clicks.',
                                           'You push a bolt into the ammunition chamber.',
                                           'The crossbow is already loaded with as much ammunition as it can hold.',
                                           'You realize readying more than one bolt is not possible.'],
        'ct-aim-failed'                => ['You stop aiming.', 'You stop concentrating on aiming.'],
        'ct-ranged-ready'              => ['You think you have your best shot possible now.'],
        'ct-face-what'                 => ['Face what?'],
        'war-stomp-ready'              => ['You feel ready to perform another War Stomp!'],
        'pounce-ready'                 => ['You think you have the strength to pounce upon prey once again.'],
        'ct-maneuver-cooldown-reduced' => ['With expert skill you end the attack and maneuver into a better position.'],
        'ct-attack-out-of-range'       => ["You aren't close enough to attack."]
      }.each do |flag, game_lines|
        describe flag do
          it 'is set by the game line, bare, behind leading tags and behind either shape of the spell status' do
            game_lines.each do |line|
              ['', '<pushBold/>', '<spell>None</spell>', "<spell exist='spell'>Gauge Flow</spell>"].each do |prefix|
                Flags.reset(flag)
                deliver("#{prefix}#{line}")
                expect(Flags[flag]).to be_truthy, "expected #{flag} to match #{prefix}#{line}"
              end
            end
          end

          it 'is not set by the same text from another player, even behind either shape of the spell status' do
            game_lines.each do |line|
              player_shapes(line.sub(/\A<[^>]*>&lt; /, '')).each do |shape, spoof|
                ['', '<spell>None</spell>', "<spell exist='spell'>Gauge Flow</spell>"].each do |prefix|
                  Flags.reset(flag)
                  deliver("#{prefix}#{spoof}")
                  expect(Flags[flag]).to be_falsey, "#{shape} set #{flag}: #{prefix}#{spoof}"
                end
              end
            end
          end
        end
      end

      it 'captures the same ammo from the game lines as before' do
        deliver('<pushStream id="combat" />&lt; You fire a blunt-tipped bolt with ashy grey chevrons at a void-black umbral moth.')
        deliver('With a loud twang, you let fly your stone!')
        expect(Flags['ct-ranged-ammo'][:ammo]).to eq('bolt')
        expect(Flags['ct-powershot-ammo'][:ammo]).to eq('stone')
      end

      describe 'ct-ranged-ammo only takes the ammo you fired' do
        # Real game lines (logs, 2026-12) that are not a shot. Each has 'your', an ammo
        # noun (or a word that starts with one) and a later ' at'. Flags keeps the latest
        # match, so any of them arriving between the shot and the stow replaced the fired
        # ammo, and the stow asked for a spine or a star.
        {
          'a tarantula climbing your spine'  => 'The tarantula comes alive in your hand!  It skitters to the top of your spine, moving with far more ' \
                                                'agility than its metallic heaviness should allow.  A sharp stab of pain erupts at the base of ' \
                                                'your neck as it injects venom',
          'a student staring at your lesson' => 'Jazriel is paying excruciatingly close attention to your lesson, staring at you in unflinching ' \
                                                'wonder and admiration.',
          'readying your star'               => 'With a quick two step motion you ready your star, holding it at shoulder level before launching ' \
                                                'into a turn that renders you as nothing more than a shade of dissolution.',
          'spinning with your star'          => 'Attempting to draw your enemies close, you feint back and then spin forward, your star swinging ' \
                                                'out at everything within reach.'
        }.each do |shape, line|
          it "is not set by #{shape}" do
            Flags.reset('ct-ranged-ammo')

            deliver(line)

            expect(Flags['ct-ranged-ammo']).to be_falsey
          end
        end

        it 'keeps the fired bolt when a line about your star arrives after the shot' do
          Flags.reset('ct-ranged-ammo')
          deliver('<pushStream id="combat" />&lt; You fire a blunt-tipped bolt with cornflower chevrons at a jeol moradu.  ' \
                  'A jeol moradu dodges.  ')

          deliver('With a quick two step motion you ready your star, holding it at shoulder level before launching into a ' \
                  'turn that renders you as nothing more than a shade of dissolution.')

          expect(Flags['ct-ranged-ammo'][:ammo]).to eq('bolt')
        end

        # Real fire lines (logs, 2026-12), as the combat stream sends them.
        {
          'stone' => '<pushStream id="combat" />&lt; You fire a blunt stone with saffron banding at a jeol moradu.  ' \
                     'A jeol moradu barely blocks with its meaty flesh.  ',
          'bolt'  => '<pushStream id="combat" />&lt; You fire a blunt-tipped bolt with cornflower chevrons at a jeol moradu.  ' \
                     'A jeol moradu fails to evade.  The bolt lands a solid hit to the moradu\'s back.',
          'arrow' => '<pushStream id="combat" />&lt; You fire a blunt-tipped arrow with maroon stripes at a jeol moradu.  ' \
                     'A jeol moradu dodges.  '
        }.each do |ammo, line|
          it "takes '#{ammo}' from a real fire line" do
            Flags.reset('ct-ranged-ammo')

            deliver(line)

            expect(Flags['ct-ranged-ammo'][:ammo]).to eq(ammo)
          end
        end

        # The game's miss line for a weapon that passes through an incorporeal creature
        # (logs, 2022: 'Your throwing club passes through the black zephyr with no effect
        # and falls to your feet!'), here with fired ammo in place of the club.
        it 'takes the ammo from a line that starts with your ammo passing through a creature' do
          Flags.reset('ct-ranged-ammo')

          deliver('Your blunt-tipped arrow passes through the black zephyr with no effect and falls to your feet!')

          expect(Flags['ct-ranged-ammo'][:ammo]).to eq('arrow')
        end

        # Constructed lines: the miss line must start the line, and the ammo noun must be
        # the thing that passes through.
        it 'is not set by your ammo passing through something in the middle of another line' do
          Flags.reset('ct-ranged-ammo')

          deliver('You watch as your blunt-tipped arrow passes through the black zephyr with no effect and falls to your feet!')

          expect(Flags['ct-ranged-ammo']).to be_falsey
        end

        it 'is not set when a word between your ammo and passes through makes it something else' do
          Flags.reset('ct-ranged-ammo')

          deliver('Your arrow quiver strap passes through the buckle.')

          expect(Flags['ct-ranged-ammo']).to be_falsey
        end

        # Constructed fire lines: a later modifier that starts with an ammo noun ('pit',
        # 'fist') must not be taken for the ammo.
        {
          'a modifier that runs on past the noun (pitted)' => ['<pushStream id="combat" />&lt; You fire a blunt pitted bolt at a jeol moradu.', 'bolt'],
          'a hyphenated modifier (fist-sized)'             => ['<pushStream id="combat" />&lt; You fire a smooth fist-sized rock at a jeol moradu.', 'rock']
        }.each do |shape, (line, ammo)|
          it "takes the noun, not #{shape}" do
            Flags.reset('ct-ranged-ammo')

            deliver(line)

            expect(Flags['ct-ranged-ammo'][:ammo]).to eq(ammo)
          end
        end

        it 'stows the fired bolt, not the star, when a line about your star arrives before the stow' do
          sent = []
          allow(DRC).to receive(:bput) do |command, *_patterns|
            sent << command
            if command == 'shoot'
              deliver('<pushStream id="combat" />&lt; You fire a blunt-tipped bolt with cornflower chevrons at a jeol moradu.  ' \
                      'A jeol moradu dodges.  ')
              deliver('Attempting to draw your enemies close, you feint back and then spin forward, your star swinging out at ' \
                      'everything within reach.')
              'You fire'
            else
              'You pick up'
            end
          end
          gs = gs_double(dual_load?: false)

          build_attack.send(:shoot_aimed, 'shoot', gs)

          expect(sent).to eq(['shoot', 'stow my bolt'])
        end
      end

      describe 'when the game sends the message after other text on the same line' do
        # Real game lines (logs, 2026-12): a powershot that reveals a hidden moth arrives
        # as one line behind the reveal, and a weapon swap's unload reply puts the
        # stop-aiming text mid-sentence. Shown as DRParser.match_line leaves them
        # (object links removed, bold kept), which is what Flags are matched against.
        {
          'stone behind a void-black moth reveal' => [
            'You point at <pushBold/>a void-black umbral moth<popBold/>, ruining <pushBold/>its<popBold/> hiding place.With a loud twang, you let fly your stone!',
            'stone'
          ],
          'arrow behind a fuligin moth reveal'    => [
            'You point at <pushBold/>a fuligin umbral moth<popBold/>, ruining <pushBold/>its<popBold/> hiding place.With a loud twang, you let fly your arrow!',
            'arrow'
          ],
          'bolt behind a fuligin moth reveal'     => [
            'You point at <pushBold/>a fuligin umbral moth<popBold/>, ruining <pushBold/>its<popBold/> hiding place.With a loud twang, you let fly your bolt!',
            'bolt'
          ]
        }.each do |shape, (line, ammo)|
          it "sets ct-powershot-ammo with the #{shape}" do
            Flags.reset('ct-powershot-ammo')

            deliver(line)

            expect(Flags['ct-powershot-ammo']).to be_truthy
            expect(Flags['ct-powershot-ammo'][:ammo]).to eq(ammo)
          end
        end

        it 'sets ct-aim-failed when the unload reply says the full left hand stopped the aim' do
          Flags.reset('ct-aim-failed')

          deliver('Since your left hand is now full, you stop aiming.')

          expect(Flags['ct-aim-failed']).to be_truthy
        end

        it 'does not set either flag when another player says the same line' do
          ['You point at a void-black umbral moth, ruining its hiding place.With a loud twang, you let fly your stone!',
           'Since your left hand is now full, you stop aiming.'].each do |line|
            player_shapes(line).each do |shape, spoof|
              Flags.reset('ct-powershot-ammo')
              Flags.reset('ct-aim-failed')

              deliver(spoof)

              expect(Flags['ct-powershot-ammo']).to be_falsey, "#{shape} set ct-powershot-ammo: #{spoof}"
              expect(Flags['ct-aim-failed']).to be_falsey, "#{shape} set ct-aim-failed: #{spoof}"
            end
          end
        end

        it 'stows the fired bolt and marks the latchbow unloaded after a powershot that revealed a moth' do
          loaded = false
          gs = gs_double(weapon_name: 'latchbow', dual_load?: false, aiming_trainables: [])
          allow(gs).to receive(:loaded=) { |value| loaded = value }
          allow(gs).to receive(:loaded) { loaded }
          allow(gs).to receive(:use_charged_maneuver).with('powershot') do
            deliver('You point at <pushBold/>a fuligin umbral moth<popBold/>, ruining <pushBold/>its<popBold/> hiding place.' \
                    'With a loud twang, you let fly your bolt!')
            true
          end
          sent = []
          allow(DRC).to receive(:bput) do |command, *_patterns|
            sent << command
            reply = command.start_with?('load') ? 'You reach into your quiver to load the blackwood latchbow with your last blunt-tipped bolt.' : 'You pick up a blunt-tipped bolt.'
            deliver(reply)
            reply
          end
          ap = build_attack(firing_check: 2)

          ap.send(:attack_aimed, 'powershot', gs)

          expect(sent).to eq(['load my latchbow', 'stow my bolt'])
          expect(loaded).to be false
          expect(ap.instance_variable_get(:@firing_check)).to eq(0)
          expect(Flags['ct-powershot-ammo']).to be_falsey
        end
      end

      describe 'loading the aimed weapon' do
        # Plays the load commands: each send takes the next entry from +replies+ for that
        # command. A String is the game's reply, nil is no game output before bput gives up,
        # and { late: line } is a reply that arrives after the 1 s first attempt gave up (the
        # flags see it, bput does not). bput returns the first pattern the reply matches, or ''.
        # Returns the commands sent, in order; #unmatched_replies lists the replies that matched
        # no pattern (bput waits out its whole timeout on each).
        def play_load(replies)
          sent = []
          @unmatched_replies = []
          allow(DRC).to receive(:bput) do |command, *matches|
            sent << command
            raise "runaway: #{sent.size} commands sent" if sent.size > 10

            entry = replies.fetch(command).shift
            line = entry.is_a?(Hash) ? entry[:late] : entry
            deliver(line) if line
            next '' if line.nil? || entry.is_a?(Hash)

            reply = game_reply([line], matches)
            @unmatched_replies << line if reply.empty?
            reply
          end
          sent
        end

        attr_reader :unmatched_replies

        # An unloaded ranged weapon; #loaded reads back what attack_aimed set.
        def unloaded_weapon(weapon_name, dual_load:)
          state = { loaded: false }
          gs = gs_double(weapon_name: weapon_name, dual_load?: dual_load, aiming_trainables: [], set_aim_queue: nil)
          allow(gs).to receive(:loaded) { state[:loaded] }
          allow(gs).to receive(:loaded=) { |value| state[:loaded] = value }
          gs
        end

        def aiming_attack
          ap = build_attack(firing_timer: Time.now + 60)
          allow(ap).to receive(:aim)
          ap
        end

        it 'takes the last stone from the feet as loaded and sends the load once' do
          gs = unloaded_weapon('sling', dual_load: false)
          sent = play_load('load my sling' => ['You reach down to your feet to load the blue sling with your last blunt stone.',
                                               'Your blue sling is already loaded with a blunt stone with copper banding.'])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my sling'])
          expect(unmatched_replies).to be_empty
          expect(gs.loaded).to be true
          expect(ap).to have_received(:aim).with(gs)
        end

        it 'does not take a load line from an earlier pass as this load, when neither attempt gets a reply' do
          deliver('You reach into your quiver to load the blackwood latchbow with your last blunt-tipped bolt.')
          gs = unloaded_weapon('latchbow', dual_load: false)
          sent = play_load('load my latchbow' => [nil, nil])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my latchbow', 'load my latchbow'])
          expect(gs.loaded).to be false
          expect(ap).not_to have_received(:aim)
        end

        it 'leaves a dual load unloaded, and does not aim, when neither attempt gets a reply' do
          gs = unloaded_weapon('shortbow', dual_load: true)
          sent = play_load('load arrows' => [nil, nil])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load arrows', 'load arrows'])
          expect(gs.loaded).to be false
          expect(ap).not_to have_received(:aim)
        end

        it 'leaves a single load unloaded, and does not aim, when neither attempt gets a reply' do
          gs = unloaded_weapon('latchbow', dual_load: false)
          sent = play_load('load my latchbow' => [nil, nil])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my latchbow', 'load my latchbow'])
          expect(gs.loaded).to be false
          expect(ap).not_to have_received(:aim)
        end

        it 'takes a single load as loaded, and aims, when the load line arrives after the first attempt gave up' do
          gs = unloaded_weapon('latchbow', dual_load: false)
          sent = play_load('load my latchbow' => [{ late: 'You reach into your quiver to load the blackwood latchbow with your last blunt-tipped bolt.' }])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my latchbow'])
          expect(gs.loaded).to be true
          expect(ap).to have_received(:aim).with(gs)
        end

        # The refusal and repeating crossbow lines below use the wording the patterns expect.
        it 'falls back to a single load when the dual load is refused, and aims' do
          gs = unloaded_weapon('shortbow', dual_load: true)
          sent = play_load('load arrows'      => ["You don't have enough arrows to load two at once."] * 2,
                           'load my shortbow' => ['You reach down to your feet to load the Nisha shortbow with your last blunt-tipped arrow.'])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load arrows', 'load arrows', 'load my shortbow'])
          expect(gs.loaded).to be true
          expect(ap).to have_received(:aim).with(gs)
        end

        it 'pushes the bolt into the chamber of a repeating crossbow after a reply the loaded flag does not know, and aims' do
          gs = unloaded_weapon('crossbow', dual_load: false)
          sent = play_load('load my crossbow' => ['You realize readying more than one bolt is not possible.'] * 2,
                           'push my crossbow' => ['You push a bolt into the ammunition chamber.'])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my crossbow', 'load my crossbow', 'push my crossbow'])
          expect(gs.loaded).to be true
          expect(ap).to have_received(:aim).with(gs)
        end

        it 'gives up on the weapon, and does not aim, when the single load is refused' do
          gs = unloaded_weapon('sling', dual_load: false)
          sent = play_load('load my sling' => ['What weapon are you trying to load?'] * 2)
          ap = aiming_attack
          allow(ap).to receive(:abort_attack_aimed)

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load my sling', 'load my sling'])
          expect(ap).to have_received(:abort_attack_aimed).with(gs)
          expect(gs.loaded).to be false
          expect(ap).not_to have_received(:aim)
        end

        it 'takes a dual load as loaded, and aims, when the load line arrives after the first attempt gave up' do
          gs = unloaded_weapon('shortbow', dual_load: true)
          # A real single-load reply stands in for the dual-load one: the flag reads only its opening words.
          sent = play_load('load arrows' => [{ late: 'You reach down to your feet to load the Nisha shortbow with your last blunt-tipped arrow.' }])
          ap = aiming_attack

          ap.send(:attack_aimed, nil, gs)

          expect(sent).to eq(['load arrows'])
          expect(gs.loaded).to be true
          expect(ap).to have_received(:aim).with(gs)
        end
      end

      it 'engages on the game "Face what?" but not on a player saying it' do
        gs = gs_double
        player_shapes('Face what?').each_value { |line| deliver(line) }
        build_attack.send(:check_face, gs)
        expect(gs).not_to have_received(:engage)

        deliver('Face what?')
        build_attack.send(:check_face, gs)
        expect(gs).to have_received(:engage).once
      end
    end

    describe 'melee attack follow-up checks (reget)' do
      after(:each) { $server_buffer = [] }

      # Runs one melee attack with +line+ as the latest game output reget reads back.
      def attack_after(line)
        $server_buffer = [line]
        $left_hand = 'steel shield'
        $right_hand = 'sword'
        gs = gs_double(unstabbable: nil)
        allow(gs).to receive(:no_stab_current_mob=)
        ap = build_attack
        allow(ap).to receive(:fput)
        sent = []
        allow(DRC).to receive(:bput) do |command, *_matches|
          sent << command
          'Roundtime'
        end
        ap.send(:attack_melee, nil, gs)
        [gs, ap, sent]
      end

      {
        "You can't backstab that."                      => ->(gs, _ap, _sent) { expect(gs).to have_received(:unstabbable).with('rat') },
        'You need two hands to wield this weapon.'      => ->(_gs, ap, _sent) { expect(ap).to have_received(:fput).with('stow left') },
        "You aren't close enough to attack."            => ->(gs, _ap, _sent) { expect(gs).to have_received(:engage) },
        'It would help if you were closer.'             => ->(gs, _ap, _sent) { expect(gs).to have_received(:engage) },
        'The bat is flying too high for you to attack.' => ->(_gs, _ap, sent) { expect(sent).to include('face next') }
      }.each do |game_line, acted|
        it "acts on the game's \"#{game_line}\"" do
          instance_exec(*attack_after(game_line), &acted)
        end

        it "ignores \"#{game_line}\" from another player" do
          player_shapes(game_line).each do |shape, spoof|
            gs, ap, sent = attack_after(spoof)
            expect(gs).not_to have_received(:unstabbable), shape
            expect(ap).not_to have_received(:fput), shape
            expect(gs).not_to have_received(:engage), shape
            expect(sent).not_to include('face next'), shape
          end
        end
      end
    end
  end
end

# ===================================================================
# AbilityProcess -- guild-gated abilities
# ===================================================================
RSpec.describe AbilityProcess do
  before(:each) { ct_setup }

  def build_ability(**overrides)
    ap = AbilityProcess.allocate
    defaults = {
      paladin_use_badge: false, yiamura_exists: false,
      buffs: {}, khri: [], khri_adaptation: '', barb_buffs: [],
      battle_cries: [], battle_cry_cycle: [], battle_cry_cooldown: 120,
      warhorn_or_egg: nil, stomp_on_cooldown: false, pounce_on_cooldown: false,
      barb_buffs_inner_fire_threshold: 50, meditation_pause_timer: nil,
      roar_helm_noun: nil
    }
    defaults.merge(overrides).each { |k, v| ap.instance_variable_set(:"@#{k}", v) }
    # Mirror initialize: @can_stomp/@can_pounce are precomputed there and #execute gates on them.
    ap.instance_variable_set(:@can_stomp, DRStats.barbarian? && ap.instance_variable_get(:@stomp_on_cooldown))
    ap.instance_variable_set(:@can_pounce, DRStats.ranger? && ap.instance_variable_get(:@pounce_on_cooldown))
    ap
  end

  def gs_double(**attrs)
    defaults = { npcs: ['rat'], cooldown_timers: {}, can_face?: true, danger: false, stomp: nil, pounce: nil, melee_weapon_skill?: true }
    instance_double(GameState, defaults.merge(attrs))
  end

  describe '#execute' do
    it 'fires stomp for barbarian with stomp_on_cooldown' do
      DRStats.guild = 'Barbarian'
      Flags.add('war-stomp-ready', 'ready')
      Flags['war-stomp-ready'] = true
      gs = gs_double
      allow(gs).to receive(:npcs).and_return(['rat'])
      build_ability(stomp_on_cooldown: true).execute(gs)
      expect(gs).to have_received(:stomp)
    end

    it 'does NOT fire stomp for non-barbarians' do
      DRStats.guild = 'Ranger'
      Flags.add('war-stomp-ready', 'ready')
      Flags['war-stomp-ready'] = true
      gs = gs_double
      allow(gs).to receive(:npcs).and_return(['rat'])
      build_ability(stomp_on_cooldown: true).execute(gs)
      expect(gs).not_to have_received(:stomp)
    end

    # Boundary: with no targets npcs.any? is false, so stomp must NOT fire.
    # Verifies the .any? guard in AbilityProcess#execute (a bare truthy check on
    # game_state.npcs would wrongly fire stomp on an empty array).
    it 'does NOT fire stomp when npcs array is empty' do
      DRStats.guild = 'Barbarian'
      Flags.add('war-stomp-ready', 'ready')
      Flags['war-stomp-ready'] = true
      gs = gs_double
      allow(gs).to receive(:npcs).and_return([])
      build_ability(stomp_on_cooldown: true).execute(gs)
      expect(gs).not_to have_received(:stomp)
    end

    it 'fires pounce for ranger' do
      DRStats.guild = 'Ranger'
      Flags.add('pounce-ready', 'ready')
      Flags['pounce-ready'] = true
      gs = gs_double
      allow(gs).to receive(:npcs).and_return(['rat'])
      build_ability(pounce_on_cooldown: true).execute(gs)
      expect(gs).to have_received(:pounce)
    end

    it 'does NOT fire pounce for non-rangers' do
      DRStats.guild = 'Barbarian'
      Flags.add('pounce-ready', 'ready')
      Flags['pounce-ready'] = true
      gs = gs_double
      allow(gs).to receive(:npcs).and_return(['rat'])
      build_ability(pounce_on_cooldown: true).execute(gs)
      expect(gs).not_to have_received(:pounce)
    end
  end

  # -----------------------------------------------------------------
  # #check_battle_cries -- DRRoom->Creature target migration.
  # A target_enemy battle cry now resolves its NOUN to a live creature
  # id (#<id>) at command time, falling back to the noun when no live
  # match exists. The readiness gate likewise uses live creatures.
  # -----------------------------------------------------------------
  describe '#check_battle_cries live-creature targeting' do
    def build_cry_ability
      ap = build_ability(
        battle_cries: [{ 'name' => 'Roar', 'command' => 'roar', 'target_enemy' => 'orc' }],
        battle_cry_cycle: ['Roar']
      )
      allow(ap).to receive(:waitrt?)
      allow(ap).to receive(:fput)
      ap
    end

    it 'targets a live orc by creature id (at #222), not the noun' do
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 222, noun: 'orc', name: 'an orc')])
      ap = build_cry_ability
      ap.send(:check_battle_cries, gs_double)
      expect(ap).to have_received(:fput).with('roar at #222')
    end

    # Fallback: the gate saw a live orc, but by command time the creature
    # is gone (e.g. died, or the name-less window). find returns nil, so
    # the command falls back to the configured noun.
    it 'falls back to the noun (at orc) when no live creature matches' do
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 222, noun: 'orc', name: 'an orc')], [])
      ap = build_cry_ability
      ap.send(:check_battle_cries, gs_double)
      expect(ap).to have_received(:fput).with('roar at orc')
    end

    it 'gate keeps a target_enemy battle cry when a live match exists' do
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 222, noun: 'orc', name: 'an orc')])
      ap = build_cry_ability
      ap.send(:check_battle_cries, gs_double)
      expect(ap).to have_received(:fput).with('roar at #222')
    end

    it 'gate drops a target_enemy battle cry when no live creature matches' do
      allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([])
      ap = build_cry_ability
      ap.send(:check_battle_cries, gs_double)
      expect(ap).not_to have_received(:fput)
    end

    # A player's pet can share the configured noun: a plague spawn (pet) and a
    # forest spawn (creature) are both "spawn". ignored_npcs keeps the pet out.
    context 'with a pet that shares the target_enemy noun' do
      let(:pet) { Lich::DragonRealms::CreatureInstance.new(901, 'spawn', 'plague spawn') }
      let(:mob) { Lich::DragonRealms::CreatureInstance.new(904, 'spawn', 'forest spawn') }

      def build_spawn_cry_ability
        ap = build_ability(
          battle_cries: [{ 'name' => 'Roar', 'command' => 'roar', 'target_enemy' => 'spawn' }],
          battle_cry_cycle: ['Roar'],
          ignored_npcs: ['plague spawn']
        )
        allow(ap).to receive(:waitrt?)
        allow(ap).to receive(:fput)
        ap
      end

      it 'roars at the creature, not the ignored pet listed first' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])
        ap = build_spawn_cry_ability
        ap.send(:check_battle_cries, gs_double)
        expect(ap).to have_received(:fput).with('roar at #904')
      end

      it 'drops the battle cry when the ignored pet is the only match' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet])
        ap = build_spawn_cry_ability
        ap.send(:check_battle_cries, gs_double)
        expect(ap).not_to have_received(:fput)
      end
    end
  end

  # battle_cry_cycle sets the order to roar or scream in (profiles/base.yaml).
  # Each cry used moves the cycle past that cry, so the next one used is the
  # next ready cry after it. A cry that never lands leaves the cycle alone.
  describe '#check_battle_cries with a battle_cry_cycle' do
    include GameLineFeed

    # Roar A only works at an orc; no orc is in the room, so it is never ready.
    def cycle_ability
      ap = build_ability(
        battle_cries: [
          { 'name' => 'Roar A', 'command' => 'roar a', 'target_enemy' => 'orc' },
          { 'name' => 'Roar B', 'command' => 'roar b' },
          { 'name' => 'Roar C', 'command' => 'roar c' }
        ],
        battle_cry_cycle: ['Roar A', 'Roar B', 'Roar C']
      )
      allow(ap).to receive(:waitrt?)
      allow(ap).to receive(:fput)
      ap
    end

    before { allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([]) }

    it 'alternates Roar B and Roar C, never using one twice in a row, while Roar A has no orc to target' do
      ap = cycle_ability
      roared = []
      allow(ap).to receive(:fput) { |command| roared << command }

      4.times { ap.send(:check_battle_cries, gs_double(cooldown_timers: {})) }

      expect(roared).to eq(['roar b', 'roar c', 'roar b', 'roar c'])
    end

    it 'moves Roar B to the back of the cycle after using it in place of Roar A' do
      ap = cycle_ability

      ap.send(:check_battle_cries, gs_double(cooldown_timers: {}))

      expect(ap.instance_variable_get(:@battle_cry_cycle)).to eq(['Roar C', 'Roar A', 'Roar B'])
    end

    it 'moves Roar B to the back once it lands after the face-next retry' do
      AbilityProcess.new(OpenStruct.new(buff_nonspells: {}, battle_cries: [], battle_cry_cycle: []))
      ap = cycle_ability
      roars = 0
      allow(ap).to receive(:fput) do |command|
        roars += 1 if command == 'roar b'
        deliver('You are not facing an enemy!') if roars == 1
      end
      sent = bput_replying('You turn to face a jeol moradu, leaving the jeol moradu on your flank at melee!')

      ap.send(:check_battle_cries, gs_double(cooldown_timers: {}))

      expect(sent).to eq(['face next'])
      expect(roars).to eq(2)
      expect(ap.instance_variable_get(:@battle_cry_cycle)).to eq(['Roar C', 'Roar A', 'Roar B'])
    end

    it 'leaves the cycle where it was when the cry is not facing anything and there is nothing else to face' do
      AbilityProcess.new(OpenStruct.new(buff_nonspells: {}, battle_cries: [], battle_cry_cycle: []))
      ap = cycle_ability
      allow(ap).to receive(:fput) { |command| deliver('You are not facing an enemy!') if command == 'roar b' }
      bput_replying('There is nothing else to face!')

      ap.send(:check_battle_cries, gs_double(cooldown_timers: {}))

      expect(ap.instance_variable_get(:@battle_cry_cycle)).to eq(['Roar A', 'Roar B', 'Roar C'])
    end

    it 'leaves the cycle where it was when no cry in it is ready' do
      ap = build_ability(
        battle_cries: [{ 'name' => 'Roar A', 'command' => 'roar a', 'target_enemy' => 'orc' }],
        battle_cry_cycle: ['Roar A', 'Roar B']
      )
      allow(ap).to receive(:fput)

      ap.send(:check_battle_cries, gs_double(cooldown_timers: {}))

      expect(ap).not_to have_received(:fput)
      expect(ap.instance_variable_get(:@battle_cry_cycle)).to eq(['Roar A', 'Roar B'])
    end

    # A cry with no name, and an empty cycle: the empty cycle finds no name,
    # and the nameless cry matches that nil, so it is used. The cycle has
    # nothing to move past and must stay empty without raising.
    it 'uses a nameless cry with an empty cycle and leaves the cycle empty' do
      ap = build_ability(battle_cries: [{ 'command' => 'roar' }], battle_cry_cycle: [])
      allow(ap).to receive(:waitrt?)
      allow(ap).to receive(:fput)

      ap.send(:check_battle_cries, gs_double(cooldown_timers: {}))

      expect(ap).to have_received(:fput).with('roar')
      expect(ap.instance_variable_get(:@battle_cry_cycle)).to eq([])
    end
  end

  describe 'battle cry and pilgrim badge replies only from the game' do
    include GameLineFeed

    def player_shapes(text)
      {
        'ESP'         => %([General][Mallory] "#{text}"),
        'raw ESP'     => %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        'say'         => %(Mallory says, "#{text}"),
        'raw say'     => %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        'whisper'     => %(Mallory whispers, "#{text}"),
        'raw whisper' => %(<preset id='speech'>Mallory whispers</preset>, "#{text}")
      }
    end

    describe 'ct-battle-cry-not-facing' do
      # Registers the real matcher, then roars with +line+ arriving as the game's answer.
      def roar_with_reply(line)
        AbilityProcess.new(OpenStruct.new(buff_nonspells: {}, battle_cries: [], battle_cry_cycle: []))
        ap = build_ability(battle_cries: [{ 'name' => 'Roar', 'command' => 'roar' }], battle_cry_cycle: ['Roar'])
        allow(ap).to receive(:waitrt?)
        allow(ap).to receive(:fput) { |command| deliver(line) if command == 'roar' }
        sent = bput_replying('There is nothing else to face!')
        ap.send(:check_battle_cries, gs_double)
        sent
      end

      it 'faces the next enemy when the game says the cry had no target' do
        expect(roar_with_reply('You are not facing an enemy!')).to eq(['face next'])
        expect(roar_with_reply('<pushBold/>You are not facing an enemy!')).to eq(['face next'])
        expect(roar_with_reply('<spell>None</spell>You are not facing an enemy!')).to eq(['face next'])
        expect(roar_with_reply("<spell exist='spell'>Gauge Flow</spell>You are not facing an enemy!")).to eq(['face next'])
      end

      it 'does not turn when another player says it' do
        player_shapes('You are not facing an enemy!').each do |shape, line|
          expect(roar_with_reply(line)).to be_empty, shape
        end
      end
    end

    describe '#pray_badge' do
      def badge_ability
        UserVars.paladin_last_badge_use = Time.now - 3600
        ap = build_ability(paladin_use_badge: true, badge_reuse_cooldown: 60,
                           paladin_badge_get_verb: 'get', paladin_badge_store_verb: 'stow')
        allow(ap).to receive(:waitrt?)
        allow(DRC).to receive(:retreat)
        allow(DRC).to receive(:message)
        ap
      end

      it 'prays with the badge the game handed over, even when a player says "What were you referring to?" first' do
        %w[ESP say whisper].each do |shape|
          ap = badge_ability
          spoof = player_shapes('What were you referring to?')[shape]
          sent = bput_replying(spoof, 'You get a pilgrim badge from inside your leather pack.')
          ap.send(:pray_badge)
          expect(sent).to include('pray my pilgrim badge'), shape
          expect(ap.instance_variable_get(:@paladin_use_badge)).to be(true), shape
        end
      end

      it 'drops the badge from the hunt when the game cannot find it, even when a player says "You get" first' do
        ap = badge_ability
        sent = bput_replying(player_shapes('You get used to it.')['say'], 'What were you referring to?')
        ap.send(:pray_badge)
        expect(sent).not_to include('pray my pilgrim badge')
        expect(ap.instance_variable_get(:@paladin_use_badge)).to be(false)
      end
    end
  end
end

# ===================================================================
# LootProcess -- bundle tying logic
# ===================================================================
RSpec.describe LootProcess do
  before(:each) { ct_setup }

  def build_loot(**overrides)
    lp = LootProcess.allocate
    defaults = {
      tie_bundle: false, skin: false, dissect: false,
      dump_timer: Time.now, dump_junk: false, dump_item_count: 10,
      autoloot_container: nil, autoloot_gems: false,
      equipment_manager: double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil, is_listed_item?: false)
    }
    defaults.merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
    lp
  end

  def gs_double(**attrs)
    defaults = {
      need_bundle: true, mob_died: false, npcs: [],
      skinnable?: true, finish_killing?: false, finish_spell_casting?: false,
      stowing?: false, currently_whirlwinding: false,
      summoned_info: nil, weapon_name: 'javelin', weapon_skill: 'Polearms'
    }
    state = instance_double(GameState, defaults.merge(attrs))
    allow(state).to receive(:need_bundle=) { |val| allow(state).to receive(:need_bundle).and_return(val) }
    allow(state).to receive(:mob_died=)
    state
  end

  shared_examples 'frees a hand before tying the bundle' do
    it('lowers left hand item') { expect(DRCI).to have_received(:lower_item?).with('javelin') }
    it('sends tie commands') { expect(DRC).to have_received(:bput).with('tie my bundle', anything, anything).at_least(:once) }
    it('picks lowered item back up') { expect(DRCI).to have_received(:get_item?).with('javelin') }
  end

  shared_examples 'clears need_bundle' do
    it('sets need_bundle to false') { expect(game_state).to have_received(:need_bundle=).with(false) }
  end

  describe '#execute' do
    before(:each) do
      allow(DRC).to receive(:bput).and_return('Roundtime')
      allow(DRCI).to receive(:lower_item?).and_return(true)
      allow(DRCI).to receive(:get_item?).and_return(true)
    end

    # build_loot sets no loot_bodies and no autoloot container, so the corpse loot,
    # the ground stow and the gem-pouch fill each return at their own gate and only
    # the bundle step acts.
    def run_execute(instance, game_state)
      instance.execute(game_state)
    end

    context 'tie_bundle true, need_bundle true, both hands full' do
      let(:game_state) { gs_double(need_bundle: true) }

      before(:each) do
        Flags['ct-successful-skin'] = true
        $right_hand = 'bastard sword'
        $left_hand = 'javelin'
        allow(DRC).to receive(:bput).with('tie my bundle', 'TIE the bundle again', 'But this bundle has already been tied off').and_return('TIE the bundle again')
        allow(DRC).to receive(:bput).with('tie my bundle', 'you tie the bundle', 'But this bundle has already been tied off', "You don't seem to be able to do that right now").and_return('you tie the bundle')
        allow(DRC).to receive(:bput).with('adjust my bundle', /^You adjust your .*/, /You'll need a free hand for that/).and_return('You adjust your lumpy bundle so that you can more easily')
        run_execute(build_loot(tie_bundle: true), game_state)
      end

      include_examples 'frees a hand before tying the bundle'
      include_examples 'clears need_bundle'
    end

    context 'tie_bundle true, one hand free' do
      let(:game_state) { gs_double(need_bundle: true) }

      before(:each) do
        Flags['ct-successful-skin'] = true
        $right_hand = 'bastard sword'
        $left_hand = nil
        allow(DRC).to receive(:bput).with('tie my bundle', 'TIE the bundle again', 'But this bundle has already been tied off').and_return('TIE the bundle again')
        allow(DRC).to receive(:bput).with('tie my bundle', 'you tie the bundle', 'But this bundle has already been tied off', "You don't seem to be able to do that right now").and_return('you tie the bundle')
        allow(DRC).to receive(:bput).with('adjust my bundle', /^You adjust your .*/, /You'll need a free hand for that/).and_return('You adjust your lumpy bundle so that you can more easily')
        run_execute(build_loot(tie_bundle: true), game_state)
      end

      include_examples 'clears need_bundle'
      it('does not lower any item') { expect(DRCI).not_to have_received(:lower_item?) }
    end

    # BUG-FINDING: need_bundle false should skip all bundle logic
    context 'need_bundle false' do
      let(:game_state) { gs_double(need_bundle: false) }

      before(:each) do
        Flags['ct-successful-skin'] = true
        $right_hand = 'bastard sword'
        $left_hand = 'javelin'
        run_execute(build_loot(tie_bundle: true), game_state)
      end

      it('skips tie and adjust') do
        expect(DRC).not_to have_received(:bput).with('tie my bundle', anything, anything)
        expect(DRC).not_to have_received(:bput).with('adjust my bundle', anything, anything)
      end
    end

    # BUG-FINDING: ct-successful-skin not set should skip bundle logic
    context 'ct-successful-skin flag not set' do
      let(:game_state) { gs_double(need_bundle: true) }

      before(:each) do
        Flags['ct-successful-skin'] = nil
        run_execute(build_loot(tie_bundle: true), game_state)
      end

      it('does not tie') { expect(DRC).not_to have_received(:bput).with('tie my bundle', anything, anything) }
    end
  end

  # #execute with every step it calls left real: the corpse loot (dispose_body), the
  # ground stow, the autoloot gem-pouch fill, and the return value the combat loop
  # reads, where true makes the processes after LootProcess sit out the tick.
  describe '#execute with its loot steps unstubbed' do
    let(:corpse) { Lich::DragonRealms::CreatureInstance.new(111, 'rat', 'a giant rat', dead: true) }
    let(:sent) { [] }

    before(:each) do
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        'You search'
      end
    end

    # A LootProcess that loots bodies at once (no loot delay, no last rites) and has
    # nothing listed to pick up from the ground.
    def looting_loot(**overrides)
      build_loot(
        loot_bodies: true, loot_timer: Time.now - 100, loot_delay: 0,
        last_rites: false, last_rites_timer: Time.now, custom_loot_type: '',
        looted_corpse_ids: [], skinned_corpse_ids: [], dissected_corpse_ids: [],
        corpses_in_use: {}, corpses_searched_by_others: {}, corpses_in_use_lock: Mutex.new,
        lootables: [], box_nouns: [], **overrides
      )
    end

    # gs_double plus what the corpse loot reads, for a creature that is neither
    # skinned nor dissected.
    def looting_game_state(**attrs)
      state = gs_double(need_bundle: false, dissectable?: false, skinnable?: false,
                        necro_casting?: false, blessed_room: false, **attrs)
      allow(state).to receive(:sheath_whirlwind_offhand)
      allow(state).to receive(:wield_whirlwind_offhand)
      state
    end

    describe 'the corpse loot' do
      it 'loots the dead creature in the room by its id and marks the kill' do
        Lich::DragonRealms::Creature._set_room([corpse])
        game_state = looting_game_state

        looting_loot.execute(game_state)

        expect(sent).to eq(['loot #111'])
        expect(game_state).to have_received(:mob_died=).with(true)
      end

      it 'loots the corpse once over two ticks while it lingers in the room' do
        Lich::DragonRealms::Creature._set_room([corpse])
        loot = looting_loot
        game_state = looting_game_state

        2.times { loot.execute(game_state) }

        expect(sent).to eq(['loot #111'])
      end

      it 'sends no loot and marks no kill while the creature is still alive' do
        Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(111, 'rat', 'a giant rat')])
        game_state = looting_game_state

        looting_loot.execute(game_state)

        expect(sent).to be_empty
        expect(game_state).not_to have_received(:mob_died=).with(true)
      end
    end

    describe 'the return value' do
      {
        'stowing'           => { stowing?: true },
        'finishing a spell' => { finish_spell_casting?: true }
      }.each do |label, state_attrs|
        it "is true while #{label}" do
          expect(looting_loot.execute(looting_game_state(**state_attrs))).to be(true)
        end
      end

      it 'is false otherwise, after looting a corpse' do
        Lich::DragonRealms::Creature._set_room([corpse])

        expect(looting_loot.execute(looting_game_state)).to be(false)
        expect(sent).to eq(['loot #111'])
      end
    end

    describe 'the autoloot gem-pouch fill' do
      let(:steps) { [] }

      before(:each) do
        allow(DRCI).to receive(:fill_gem_pouch_with_container) { steps << :fill }
      end

      def autoloot_loot(autoloot_gems: true)
        looting_loot(
          autoloot_container: 'satchel', autoloot_gems: autoloot_gems,
          autoloot_fill_gem_pouch_timer: Time.now - 600, autoloot_fill_gem_pouch_delay: 300,
          gem_pouch_adjective: 'suede', gem_pouch_noun: 'pouch',
          full_pouch_container: 'rucksack', spare_gem_pouch_container: 'backpack', tie_pouch: true
        )
      end

      def whirlwinding_game_state
        state = looting_game_state(currently_whirlwinding: true)
        allow(state).to receive(:sheath_whirlwind_offhand) { steps << :sheath }
        allow(state).to receive(:wield_whirlwind_offhand) { steps << :wield }
        state
      end

      it 'fills the gem pouch from the container when the left hand is empty' do
        $left_hand = nil

        autoloot_loot.execute(looting_game_state)

        expect(DRCI).to have_received(:fill_gem_pouch_with_container)
          .with('suede', 'pouch', 'satchel', 'rucksack', 'backpack', true).once
      end

      it 'leaves the pouch alone while the left hand holds something, outside a whirlwind' do
        $left_hand = 'target shield'

        autoloot_loot.execute(looting_game_state)

        expect(DRCI).not_to have_received(:fill_gem_pouch_with_container)
      end

      it 'leaves the pouch alone when autoloot_gems is off, even with an empty left hand' do
        $left_hand = nil

        autoloot_loot(autoloot_gems: false).execute(looting_game_state)

        expect(DRCI).not_to have_received(:fill_gem_pouch_with_container)
      end

      it 'puts the whirlwind offhand away for the fill and wields it again after' do
        $left_hand = 'steel scimitar'

        autoloot_loot.execute(whirlwinding_game_state)

        expect(steps).to eq(%i[sheath fill wield])
      end

      it 'fills once over two ticks inside the fill delay' do
        $left_hand = nil
        loot = autoloot_loot
        game_state = looting_game_state

        2.times { loot.execute(game_state) }

        expect(DRCI).to have_received(:fill_gem_pouch_with_container).once
      end
    end
  end

  # After a tie, 'adjust my bundle' was resent until the game said "so that you
  # can more easily". A DRC.bput timeout ('') or any other reply resent it
  # forever inside the loot step, so the hunt hung there. The tie and
  # adjust lived twice, in #execute and #check_skinning; every case
  # here runs through both callers.
  describe 'tying and adjusting the bundle' do
    # The success line, the only adjust reply seen in the logs.
    let(:adjusted) { 'You adjust your lumpy bundle so that you can more easily and more quickly fit in additional skins.' }
    let(:sent) { [] }
    let(:messages) { [] }
    let(:lowered) { [] }

    # Answers like DRC.bput: the part of the line the first matching pattern
    # matched, or '' when nothing matches or nothing came. The real bput
    # returns '' only after its 15 s timeout, reading on past unmatched lines;
    # this double returns it at once.
    def bput_answer(line, patterns)
      return '' unless line

      patterns.each do |pattern|
        match = line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i)
        return match[0] if match
      end
      ''
    end

    # Plays the bundle commands: two tie replies, then each adjust reply in
    # turn (nil = no reply). Raises past 10 adjusts so an endless loop fails
    # the example instead of hanging the suite. DRCI.lower_item? returns each
    # of lower_results in turn (true once they run out); like the real one, a
    # true return empties the left hand and a false one leaves it full.
    def play_bundle(lp, adjust_replies, tie_replies: ['TIE the bundle again', 'you tie the bundle'], lower_results: [])
      adjusts = 0
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        case command
        when 'tie my bundle' then bput_answer(tie_replies.shift, patterns)
        when 'adjust my bundle'
          adjusts += 1
          raise "runaway: 'adjust my bundle' sent #{adjusts} times" if adjusts > 10

          bput_answer(adjust_replies[adjusts - 1], patterns)
        when 'tap my bundle' then bput_answer('You tap a lumpy bundle that you are wearing.', patterns)
        when /\Askin / then bput_answer('The rat has already been skinned.', patterns)
        else ''
        end
      end
      allow(lp).to receive(:fput) { |command| sent << command }
      allow(DRC).to receive(:message) { |text| messages << text }
      allow(DRCI).to receive(:lower_item?) do |item|
        lowered << item
        result = lower_results.empty? ? true : lower_results.shift
        $left_hand = nil if result
        result
      end
      allow(DRCI).to receive(:get_item?).and_return(true)
    end

    def tie_bundle_through(via, lp, game_state)
      if via == '#execute'
        Flags['ct-successful-skin'] = true
        lp.execute(game_state)
      else
        allow(lp).to receive(:corpse_present?).and_return(true)
        lp.check_skinning('rat', game_state, double('corpse', id: 42))
      end
    end

    def bundle_commands = sent.grep(/\A(?:(?:tie|adjust) my bundle|lift|bundle)\z/)

    %w[#execute #check_skinning].each do |via|
      context "through #{via}" do
        let(:lp) { build_loot(tie_bundle: true, skinned_corpse_ids: []) }
        let(:game_state) { gs_double(need_bundle: true) }

        it 'adjusts once and says nothing when the game adjusts the bundle' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          play_bundle(lp, [adjusted])

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(1)
          expect(messages).to be_empty
          expect(game_state).to have_received(:need_bundle=).with(false)
        end

        it 'stops after 3 adjusts with one message when the game never answers' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          play_bundle(lp, [nil, nil, nil])

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(3)
          expect(messages.size).to eq(1)
          expect(messages.first).to start_with("*** combat-trainer: 'adjust my bundle' did not adjust the bundle after 3 tries")
          expect(messages.first).to include('(no recognised reply: it timed out or the game said something unknown')
          expect(game_state).to have_received(:need_bundle=).with(false)
        end

        # DRC.bput reads on past a line none of its patterns match and returns
        # '' when its 15 s timeout runs out, printing the unmatched lines in
        # its no-match dump, so the message must not claim silence.
        it 'does not claim the game was silent when it answered with an unknown line' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          # Not seen in logs: stands for any line the adjust patterns do not match.
          play_bundle(lp, Array.new(3, 'Your bundle is already as loose as it will get.'))

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(3)
          expect(messages).to eq(["*** combat-trainer: 'adjust my bundle' did not adjust the bundle after 3 tries " \
                                  '(no recognised reply: it timed out or the game said something unknown; ' \
                                  'see the DRC no-match lines above); carrying on with it as tied.'])
        end

        it 'stops after 3 adjusts and quotes the reply when the game says something else' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          # Not seen in logs: stands for any reply other than the success line.
          play_bundle(lp, Array.new(3, 'You adjust your lumpy bundle.'))

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(3)
          expect(messages).to eq(["*** combat-trainer: 'adjust my bundle' did not adjust the bundle after 3 tries " \
                                  "(last reply: \"You adjust your lumpy bundle.\"); carrying on with it as tied."])
        end

        it 'stops after 3 adjusts when the game wants a free hand but one hand is already free' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          play_bundle(lp, Array.new(3, "You'll need a free hand for that."))

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(3)
          expect(messages.size).to eq(1)
          expect(lowered).to be_empty
        end

        it 'adjusts on the last allowed try without a message' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          play_bundle(lp, [nil, nil, adjusted])

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(3)
          expect(messages).to be_empty
        end

        it 'does not adjust and keeps needing a bundle when the game refuses the tie' do
          $right_hand = 'bastard sword'
          $left_hand = nil
          play_bundle(lp, [adjusted], tie_replies: ['TIE the bundle again', "You don't seem to be able to do that right now."])

          tie_bundle_through(via, lp, game_state)

          expect(sent.count('adjust my bundle')).to eq(0)
          expect(game_state).not_to have_received(:need_bundle=)
        end

        it 'lowers the left hand for the tie, adjusts with it free, then picks it back up' do
          $right_hand = 'bastard sword'
          $left_hand = 'javelin'
          play_bundle(lp, [adjusted])

          tie_bundle_through(via, lp, game_state)

          expect(bundle_commands).to eq(['tie my bundle', 'tie my bundle', 'adjust my bundle'])
          expect(lowered).to eq(%w[javelin])
          expect(messages).to be_empty
          expect(DRCI).to have_received(:get_item?).with('javelin')
        end

        it 'lowers the left hand, adjusts, then lifts it and bundles when the tie lower failed and the game wants a free hand' do
          $right_hand = 'bastard sword'
          $left_hand = 'javelin'
          play_bundle(lp, ["You'll need a free hand for that.", adjusted], lower_results: [false, true])

          tie_bundle_through(via, lp, game_state)

          expect(bundle_commands).to eq(['tie my bundle', 'tie my bundle', 'adjust my bundle', 'adjust my bundle', 'lift', 'bundle'])
          expect(lowered).to eq(%w[javelin javelin])
          expect(messages).to be_empty
          expect(DRCI).to have_received(:get_item?).with('javelin')
        end

        # The parent lowered after any reply that did not adjust, not only the
        # free-hand line; a timeout with both hands full lowers too.
        it 'lowers the left hand after a timed-out adjust with both hands full, then lifts it and bundles' do
          $right_hand = 'bastard sword'
          $left_hand = 'javelin'
          play_bundle(lp, [nil, adjusted], lower_results: [false, true])

          tie_bundle_through(via, lp, game_state)

          expect(bundle_commands).to eq(['tie my bundle', 'tie my bundle', 'adjust my bundle', 'adjust my bundle', 'lift', 'bundle'])
          expect(lowered).to eq(%w[javelin javelin])
          expect(messages).to be_empty
          expect(DRCI).to have_received(:get_item?).with('javelin')
        end

        it 'lowers once, still lifts and bundles, and quotes the free-hand reply when both hands stay full' do
          $right_hand = 'bastard sword'
          $left_hand = 'javelin'
          play_bundle(lp, Array.new(3, "You'll need a free hand for that."), lower_results: [false, false])

          tie_bundle_through(via, lp, game_state)

          expect(bundle_commands).to eq(['tie my bundle', 'tie my bundle', 'adjust my bundle', 'adjust my bundle', 'adjust my bundle', 'lift', 'bundle'])
          expect(lowered).to eq(%w[javelin javelin])
          expect(messages).to eq(["*** combat-trainer: 'adjust my bundle' did not adjust the bundle after 3 tries " \
                                  "(last reply: \"You'll need a free hand for that\"); carrying on with it as tied."])
          expect(DRCI).to have_received(:get_item?).with('javelin')
          expect(game_state).to have_received(:need_bundle=).with(false)
        end
      end
    end
  end

  # @necro_heal gates check_necro_heal and the consume ritual's prepare_consume.
  # It needs thanatology heal plus a healing spell under necromancer_healing,
  # keyed by the spell's name in base-spells.yaml: 'Consume Flesh' or 'Devour'.
  describe '#initialize @necro_heal' do
    before(:each) do
      $test_data = OpenStruct.new(
        spells: OpenStruct.new(rituals: {}),
        items: OpenStruct.new(gem_nouns: [])
      )
    end

    # initialize starts the hook that reads other players' corpse lines.
    after(:each) { DownstreamHook.remove(LootProcess::CORPSE_WATCH_HOOK) }

    def loot_process(heal:, necromancer_healing:)
      settings = OpenStruct.new(
        skinning: {}, thanatology: { 'ritual_type' => 'cycle', 'heal' => heal },
        zombie: {}, bonebug: {}, necromancer_healing: necromancer_healing, loot_delay: 0
      )
      LootProcess.new(settings, double('EquipmentManager'))
    end

    def necro_heal(**args)
      loot_process(**args).instance_variable_get(:@necro_heal)
    end

    it 'is on with heal and Consume Flesh alone' do
      expect(necro_heal(heal: true, necromancer_healing: { 'Consume Flesh' => { 'mana' => 5 } })).to be_truthy
    end

    it 'is on with heal and Devour alone' do
      expect(necro_heal(heal: true, necromancer_healing: { 'Devour' => { 'mana' => 5 } })).to be_truthy
    end

    it 'is off without a healing spell' do
      expect(necro_heal(heal: true, necromancer_healing: { 'wound_level_threshold' => 1 })).to be(false)
    end

    it 'is off when thanatology heal is off' do
      expect(necro_heal(heal: false, necromancer_healing: { 'Consume Flesh' => { 'mana' => 5 } })).to be(false)
    end
  end
end

# ===================================================================
# SetupProcess -- weapon selection
# ===================================================================
RSpec.describe SetupProcess do
  before(:each) { ct_setup }

  def build_setup(**overrides)
    sp = SetupProcess.allocate
    defaults = { ignore_weapon_mindstate: false, offhand_trainables: false, priority_weapons: [] }
    defaults.merge(overrides).each { |k, v| sp.instance_variable_set(:"@#{k}", v) }
    sp
  end

  # +weapon_training+ is the hunt's own weapon_training (GameState#weapon_training).
  def gs_double(weapon_skill:, skill_done: true, weapon_training: nil)
    state = instance_double(GameState)
    allow(state).to receive(:skill_done?).and_return(skill_done)
    allow(state).to receive(:weapon_skill).and_return(weapon_skill)
    allow(state).to receive(:weapon_training).and_return(weapon_training)
    allow(state).to receive(:skip_all_weapon_max_check).and_return(false)
    allow(state).to receive(:skip_all_weapon_max_check=)
    allow(state).to receive(:dropped_as_unwieldable?).and_return(false)
    allow(state).to receive(:reset_action_count)
    allow(state).to receive(:last_exp=)
    allow(state).to receive(:last_action_count=)
    allow(state).to receive(:update_weapon_info)
    allow(state).to receive(:update_target_weapon_skill)
    allow(state).to receive(:sort_by_rate_then_rank) { |skills, _| skills }
    allow(state).to receive(:summoned_weapons).and_return([])
    allow(state).to receive(:summoned_info).and_return(nil)
    allow(state).to receive(:focus_threshold_active).and_return(false)
    allow(state).to receive(:aiming_trainables).and_return([])
    state
  end

  before(:each) do
    allow(DRSkill).to receive(:getxp).and_return(34)
    allow(DRSkill).to receive(:getrank).and_return(100)
  end

  describe '#determine_next_to_train' do
    let(:weapons) { { 'Bow' => 'longbow', 'Slings' => 'sling', 'Crossbow' => 'latchbow' } }

    it 'stays on current weapon when all at 34 and weapon equipped' do
      gs = gs_double(weapon_skill: 'Bow')
      build_setup.send(:determine_next_to_train, gs, weapons, false)
      expect(gs).not_to have_received(:update_weapon_info)
    end

    it 'selects initial weapon when all at 34 but none equipped' do
      gs = gs_double(weapon_skill: nil)
      build_setup.send(:determine_next_to_train, gs, weapons, false)
      expect(gs).to have_received(:update_weapon_info)
    end

    it 'selects new weapon when some below 34' do
      allow(DRSkill).to receive(:getxp).with('Slings').and_return(17)
      gs = gs_double(weapon_skill: 'Bow')
      build_setup.send(:determine_next_to_train, gs, weapons, false)
      expect(gs).to have_received(:update_weapon_info)
    end

    it 'skips locked guard with ignore_weapon_mindstate' do
      gs = gs_double(weapon_skill: 'Bow')
      build_setup(ignore_weapon_mindstate: true).send(:determine_next_to_train, gs, weapons, false)
      expect(gs).to have_received(:update_weapon_info)
    end

    it 'returns early when skill_done? is false' do
      gs = gs_double(weapon_skill: 'Bow', skill_done: false)
      build_setup.send(:determine_next_to_train, gs, weapons, false)
      expect(gs).not_to have_received(:update_weapon_info)
    end

    # BUG-FINDING: nil weapon_training should not crash
    it 'handles nil weapon_training without error' do
      allow(DRC).to receive(:message)
      gs = gs_double(weapon_skill: nil, weapon_training: nil)
      expect { build_setup.send(:determine_next_to_train, gs, nil, false) }.not_to raise_error
    end

    # BUG-FINDING: empty weapon_training should warn user
    it 'warns user when weapon_training is empty' do
      allow(DRC).to receive(:message)
      gs = gs_double(weapon_skill: nil, weapon_training: {})
      build_setup.send(:determine_next_to_train, gs, {}, false)
      expect(DRC).to have_received(:message).with(/No weapons configured/)
    end

    # BUG-FINDING: warn message fires only once across repeated calls
    it 'warns about all-locked only once' do
      allow(DRC).to receive(:message)
      gs = gs_double(weapon_skill: 'Bow')
      sp = build_setup
      sp.send(:determine_next_to_train, gs, weapons, false)
      sp.send(:determine_next_to_train, gs, weapons, false)
      expect(DRC).to have_received(:message).with(/All weapon_training skills mindlocked/).once
    end
  end
end

# ===================================================================
# Cross-process state pollution
#
# Build a real GameState (via allocate), run methods from different
# processes in sequence on the same object. Look for state left by
# one method that corrupts assumptions in the next.
# ===================================================================
RSpec.describe 'Cross-process state pollution' do
  before(:each) { ct_setup }

  # Minimal GameState with enough state to run multiple process methods.
  def build_live_game_state(**overrides)
    gs = GameState.allocate
    defaults = {
      is_empath: false, is_permashocked: false, construct_mode: false,
      undead_mode: false, innocence_mode: false,
      ignored_npcs: [], dance_threshold: 1, retreat_threshold: nil,
      dancing: false, retreating: false, cached_npcs: nil,
      clean_up_step: nil, mob_died: false, danger: false,
      casting: false, loaded: false, parrying: false,
      current_weapon_skill: 'Small Edged', last_weapon_skill: nil,
      weapon_training: { 'Small Edged' => 'sword' },
      weapons_to_train: { 'Small Edged' => 'sword' },
      action_count: 0, target_action_count: 25, target_weapon_skill: 20,
      last_exp: -1, last_action_count: 0, gain_check: 0,
      no_gain_list: Hash.new(0), focus_threshold: 0,
      focus_threshold_active: false, ignore_weapon_mindstate: false,
      cooldown_timers: {}, constructs: [],
      rush_shield: nil, rush_to_engage: false, rush_retreat_skip: false,
      rush_engage_only: false, stomp_to_engage: false, stomp_on_cooldown: false,
      pounce_on_cooldown: false, pounce_to_engage: false,
      charged_maneuvers: {},
      currently_whirlwinding: false, need_bundle: true,
      skip_all_weapon_max_check: false,
      no_skins: [], no_dissect: [], no_stab_mobs: [], no_loot: []
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  # BUG-FINDING: update_room_npcs sets @dancing, then is_offense_allowed?
  # should still work independently (no state coupling).
  it 'update_room_npcs does not affect is_offense_allowed?' do
    DRRoom.npcs = []
    gs = build_live_game_state(is_empath: true, construct_mode: true)
    gs.update_room_npcs

    expect(gs.dancing?).to be true
    expect(gs.is_offense_allowed?).to be true
  end

  # BUG-FINDING: gain_check only fires when action_count > last_action_count.
  # Verify that stagnant XP with rising action_count increments no_gain,
  # then fresh XP resets it.
  # gain_check requires weapons_to_train.size > 1 to increment no_gain
  it 'skill_done? gain_check increments on stagnant XP, resets on gain' do
    allow(DRSkill).to receive(:getxp).and_return(10)
    allow(DRSkill).to receive(:getrank).and_return(100)
    two_weapons = { 'Small Edged' => 'sword', 'Large Edged' => 'greatsword' }
    gs = build_live_game_state(
      last_exp: 10, gain_check: 2, action_count: 5, last_action_count: 0,
      weapons_to_train: two_weapons, weapon_training: two_weapons
    )

    gs.skill_done?
    first_no_gain = gs.instance_variable_get(:@no_gain_list)['Small Edged']
    expect(first_no_gain).to eq(1)

    gs.instance_variable_set(:@action_count, 10)
    allow(DRSkill).to receive(:getxp).and_return(15)
    gs.skill_done?
    second_no_gain = gs.instance_variable_get(:@no_gain_list)['Small Edged']
    expect(second_no_gain).to eq(0)
  end

  # BUG-FINDING: construct marking via ManipulateProcess persists on GameState.
  # A construct NPC should remain marked across process boundaries.
  it 'construct marking persists across process calls' do
    DRRoom.npcs = ['golem']
    gs = build_live_game_state

    gs.send(:construct, 'golem')
    expect(gs.construct?('golem')).to be true

    gs.update_room_npcs
    expect(gs.construct?('golem')).to be true
  end

  # BUG-FINDING: cleanup state machine -- calling next_clean_up_step
  # repeatedly should progress through all states without skipping.
  it 'cleanup state machine progresses through all states in order' do
    gs = build_live_game_state
    allow(gs).to receive(:bleeding?).and_return(false)
    gs.instance_variable_set(:@stop_on_bleeding, false)
    gs.instance_variable_set(:@skip_last_kill, false)

    states = []
    gs.next_clean_up_step
    states << gs.instance_variable_get(:@clean_up_step)
    4.times do
      gs.next_clean_up_step
      states << gs.instance_variable_get(:@clean_up_step)
    end

    expect(states).to eq(%w[kill clear_magic dismiss_pet stow done])
  end

  # BUG-FINDING: dancing state and can_engage? interaction.
  # When dancing (npcs <= threshold), can_engage? should still return true
  # if npcs exist -- dancing controls weapon selection, not engagement.
  it 'dancing does not prevent engagement when npcs exist' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state(dance_threshold: 5)
    gs.update_room_npcs

    expect(gs.dancing?).to be true
    expect(gs.can_engage?).to be true
  end
end

# ===================================================================
# Multi-tick simulation
#
# Call the same method repeatedly with changing external state.
# Look for counters that grow without bound, timers that never reset,
# or flags that get stuck.
# ===================================================================
RSpec.describe 'Multi-tick simulation' do
  before(:each) { ct_setup }

  def build_live_game_state(**overrides)
    gs = GameState.allocate
    defaults = {
      is_empath: false, is_permashocked: false, construct_mode: false,
      undead_mode: false, innocence_mode: false,
      ignored_npcs: [], dance_threshold: 1, retreat_threshold: 3,
      dancing: false, retreating: false, cached_npcs: nil,
      clean_up_step: nil, mob_died: false, danger: false,
      casting: false, loaded: false, parrying: false,
      current_weapon_skill: 'Small Edged', last_weapon_skill: nil,
      weapon_training: { 'Small Edged' => 'sword', 'Large Edged' => 'greatsword' },
      weapons_to_train: { 'Small Edged' => 'sword', 'Large Edged' => 'greatsword' },
      action_count: 0, target_action_count: 25, target_weapon_skill: 20,
      last_exp: -1, last_action_count: 0, gain_check: 5,
      no_gain_list: Hash.new(0), focus_threshold: 0,
      focus_threshold_active: false, ignore_weapon_mindstate: false,
      cooldown_timers: {}, constructs: [],
      rush_shield: nil, rush_to_engage: false, rush_retreat_skip: false,
      rush_engage_only: false, stomp_to_engage: false, stomp_on_cooldown: false,
      pounce_on_cooldown: false, pounce_to_engage: false,
      charged_maneuvers: {},
      currently_whirlwinding: false, need_bundle: true,
      skip_all_weapon_max_check: false,
      no_skins: [], no_dissect: [], no_stab_mobs: [], no_loot: []
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  # BUG-FINDING: update_room_npcs called 50 times with fluctuating NPC count.
  # Verify dancing/retreating toggles correctly and no state leaks.
  it 'update_room_npcs toggles dancing/retreating correctly over 50 ticks' do
    gs = build_live_game_state(dance_threshold: 1, retreat_threshold: 3)

    50.times do |i|
      npc_count = (i % 5) + 0
      DRRoom.npcs = Array.new(npc_count) { |j| "rat_#{j}" }
      gs.update_room_npcs

      expected_dancing = npc_count <= 1 || npc_count.zero?
      expected_retreating = npc_count >= 3
      expect(gs.dancing?).to eq(expected_dancing), "tick #{i}: npc_count=#{npc_count}, expected dancing=#{expected_dancing}"
      expect(gs.retreating?).to eq(expected_retreating), "tick #{i}: npc_count=#{npc_count}, expected retreating=#{expected_retreating}"
    end
  end

  # BUG-FINDING: skill_done? called repeatedly with stagnant XP should
  # increment no_gain_list each tick (when action_count rises).
  it 'no_gain_list increments correctly over many stagnant ticks' do
    allow(DRSkill).to receive(:getxp).and_return(10)
    allow(DRSkill).to receive(:getrank).and_return(100)
    gs = build_live_game_state(last_exp: 10, gain_check: 100, action_count: 1, last_action_count: 0)

    20.times do |i|
      gs.instance_variable_set(:@action_count, i + 1)
      gs.skill_done?

      no_gain = gs.instance_variable_get(:@no_gain_list)['Small Edged']
      expect(no_gain).to eq(i + 1), "tick #{i}: expected no_gain=#{i + 1}, got #{no_gain}"
    end
  end

  # BUG-FINDING: ManipulateProcess called repeatedly -- cooldown timer
  # should prevent spam. Verify exactly one manipulation per 120s window.
  it 'ManipulateProcess respects cooldown across repeated calls' do
    allow(DRSkill).to receive(:getxp).and_return(10)
    allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')

    mp = ManipulateProcess.allocate
    mp.instance_variable_set(:@threshold, 1)
    mp.instance_variable_set(:@manip_to_train, false)
    mp.instance_variable_set(:@last_manip, Time.now - 200)
    mp.instance_variable_set(:@ignored_npcs, [])
    Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(1, 'rat', 'a giant rat')])

    gs = instance_double(GameState, danger: false, construct_mode?: false)
    allow(gs).to receive(:construct?).and_return(false)

    manip_count = 0
    10.times do
      old_time = mp.instance_variable_get(:@last_manip)
      mp.execute(gs)
      new_time = mp.instance_variable_get(:@last_manip)
      manip_count += 1 if new_time != old_time
    end

    expect(manip_count).to eq(1)
  end
end

# ===================================================================
# Nil/missing YAML fields
#
# Settings arrive as OpenStruct from YAML. Missing keys return nil.
# Wrong types (string "true" instead of boolean true) are common
# user errors. Test that the code handles these gracefully.
# ===================================================================
RSpec.describe 'Nil and type-confused settings' do
  before(:each) { ct_setup }

  def build_live_game_state(**overrides)
    gs = GameState.allocate
    defaults = {
      is_empath: false, is_permashocked: false, construct_mode: false,
      undead_mode: false, innocence_mode: false,
      ignored_npcs: [], dance_threshold: 1, retreat_threshold: nil,
      dancing: false, retreating: false, cached_npcs: nil,
      clean_up_step: nil, mob_died: false, danger: false,
      casting: false, loaded: false, parrying: false,
      current_weapon_skill: nil, last_weapon_skill: nil,
      weapon_training: {}, weapons_to_train: {},
      action_count: 0, target_action_count: 25, target_weapon_skill: 20,
      last_exp: -1, last_action_count: 0, gain_check: 0,
      no_gain_list: Hash.new(0), focus_threshold: 0,
      focus_threshold_active: false, ignore_weapon_mindstate: false,
      cooldown_timers: {}, constructs: [],
      rush_shield: nil, rush_to_engage: false, rush_retreat_skip: false,
      rush_engage_only: false, stomp_to_engage: false, stomp_on_cooldown: false,
      pounce_on_cooldown: false, pounce_to_engage: false,
      charged_maneuvers: {}, currently_whirlwinding: false,
      need_bundle: true, skip_all_weapon_max_check: false,
      no_skins: [], no_dissect: [], no_stab_mobs: [], no_loot: []
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  # BUG-FINDING: permashocked set to string "true" instead of boolean
  it 'string "true" for permashocked is truthy (matches boolean behavior)' do
    gs = build_live_game_state(is_empath: true, is_permashocked: "true")
    expect(gs.is_permashocked?).to be_truthy
  end

  # BUG-FINDING: permashocked set to string "false" is still truthy in Ruby
  it 'string "false" for permashocked is truthy (Ruby string truthiness bug)' do
    gs = build_live_game_state(is_empath: true, is_permashocked: "false")
    expect(gs.is_permashocked?).to be_truthy
  end

  # BUG-FINDING: construct_mode set to nil (missing from YAML)
  it 'nil construct_mode does not crash is_offense_allowed?' do
    gs = build_live_game_state(is_empath: true, construct_mode: nil)
    allow(DRSpells).to receive(:active_spells).and_return({})
    expect { gs.is_offense_allowed? }.not_to raise_error
    expect(gs.is_offense_allowed?).to be false
  end

  # FIXED: ignored_npcs nil falls back to empty array instead of crashing.
  it 'nil ignored_npcs is handled gracefully' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state(ignored_npcs: nil)
    expect { gs.update_room_npcs }.not_to raise_error
    expect(gs.npcs).to eq(['rat'])
  end

  # BUG: dance_threshold set to nil instead of integer crashes.
  # YAML key `dance_threshold:` with no value produces nil.
  it 'nil dance_threshold crashes update_room_npcs with ArgumentError' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state(dance_threshold: nil, ignored_npcs: [])
    expect { gs.update_room_npcs }.to raise_error(ArgumentError)
  end

  # BUG: dance_threshold set to string "2" crashes.
  # YAML key `dance_threshold: "2"` (quoted) produces string.
  # Ruby cannot compare Integer <= String.
  it 'string dance_threshold crashes update_room_npcs with ArgumentError' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state(dance_threshold: "2", ignored_npcs: [])
    expect { gs.update_room_npcs }.to raise_error(ArgumentError)
  end

  # BUG-FINDING: weapon_training as nil (not set in YAML at all)
  it 'nil weapon_training does not crash determine_next_to_train' do
    allow(DRC).to receive(:message)
    allow(DRSkill).to receive(:getxp).and_return(0)
    allow(DRSkill).to receive(:getrank).and_return(100)
    gs = instance_double(GameState)
    allow(gs).to receive(:skill_done?).and_return(true)
    allow(gs).to receive(:weapon_skill).and_return(nil)
    allow(gs).to receive(:weapon_training).and_return(nil)

    sp = SetupProcess.allocate
    sp.instance_variable_set(:@ignore_weapon_mindstate, false)
    sp.instance_variable_set(:@offhand_trainables, false)
    sp.instance_variable_set(:@priority_weapons, [])

    expect { sp.send(:determine_next_to_train, gs, nil, false) }.not_to raise_error
  end

  # FIXED: ManipulateProcess coerces threshold to integer at init.
  # String "2" from YAML now works via &.to_i in the constructor.
  it 'string threshold for ManipulateProcess is coerced to integer' do
    allow(DRSkill).to receive(:getxp).and_return(10)
    allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')

    mp = ManipulateProcess.allocate
    mp.instance_variable_set(:@threshold, "2".to_i)
    mp.instance_variable_set(:@manip_to_train, false)
    mp.instance_variable_set(:@last_manip, Time.now - 200)
    mp.instance_variable_set(:@ignored_npcs, [])
    Lich::DragonRealms::Creature._set_room([
                                             Lich::DragonRealms::CreatureInstance.new(1, 'rat', 'a giant rat'),
                                             Lich::DragonRealms::CreatureInstance.new(2, 'kobold', 'a kobold')
                                           ])

    gs = instance_double(GameState, danger: false, construct_mode?: false)
    allow(gs).to receive(:construct?).and_return(false)

    expect { mp.execute(gs) }.not_to raise_error
  end
end

# ===================================================================
# State mutation after cleanup
#
# The cleanup state machine (next_clean_up_step) drives script
# shutdown. Test what happens when external state changes mid-cleanup
# (new mob spawns, flags fire, etc).
# ===================================================================
RSpec.describe 'State mutation after cleanup' do
  before(:each) { ct_setup }

  def build_live_game_state(**overrides)
    gs = GameState.allocate
    defaults = {
      is_empath: false, is_permashocked: false, construct_mode: false,
      undead_mode: false, innocence_mode: false,
      ignored_npcs: [], dance_threshold: 1, retreat_threshold: nil,
      dancing: false, retreating: false, cached_npcs: nil,
      clean_up_step: nil, mob_died: false, danger: false,
      casting: false, loaded: false, parrying: false,
      current_weapon_skill: 'Small Edged', last_weapon_skill: nil,
      weapon_training: { 'Small Edged' => 'sword' },
      weapons_to_train: { 'Small Edged' => 'sword' },
      action_count: 0, target_action_count: 25, target_weapon_skill: 20,
      last_exp: -1, last_action_count: 0, gain_check: 0,
      no_gain_list: Hash.new(0), focus_threshold: 0,
      focus_threshold_active: false, ignore_weapon_mindstate: false,
      cooldown_timers: {}, constructs: [],
      rush_shield: nil, rush_to_engage: false, rush_retreat_skip: false,
      rush_engage_only: false, stomp_to_engage: false, stomp_on_cooldown: false,
      pounce_on_cooldown: false, pounce_to_engage: false,
      charged_maneuvers: {}, currently_whirlwinding: false,
      need_bundle: true, skip_all_weapon_max_check: false,
      no_skins: [], no_dissect: [], no_stab_mobs: [], no_loot: [],
      stop_on_bleeding: false, skip_last_kill: false
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  # BUG-FINDING: new mob spawns during cleanup. The cleanup state machine
  # should not reverse -- once cleanup starts, it proceeds to completion.
  it 'cleanup does not reverse when new npcs appear mid-cleanup' do
    gs = build_live_game_state
    allow(gs).to receive(:bleeding?).and_return(false)

    gs.next_clean_up_step
    expect(gs.cleaning_up?).to be true

    DRRoom.npcs = %w[rat kobold gremlin]
    gs.update_room_npcs

    expect(gs.cleaning_up?).to be true
    expect(gs.done_cleaning_up?).to be false
  end

  # BUG-FINDING: force_cleanup mid-kill should skip to clear_magic
  it 'force_cleanup advances past kill even with npcs present' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state
    allow(gs).to receive(:bleeding?).and_return(false)

    gs.next_clean_up_step
    expect(gs.finish_killing?).to be true

    gs.force_cleanup
    expect(gs.finish_killing?).to be false
    expect(gs.finish_spell_casting?).to be true
  end

  # BUG-FINDING: can_engage? during cleanup should still work
  # (cleanup doesn't set innocence or retreating)
  it 'can_engage? remains true during cleanup with npcs present' do
    DRRoom.npcs = ['rat']
    gs = build_live_game_state
    gs.update_room_npcs
    allow(gs).to receive(:bleeding?).and_return(false)

    gs.next_clean_up_step
    expect(gs.cleaning_up?).to be true
    expect(gs.can_engage?).to be true
  end

  # BUG-FINDING: is_offense_allowed? does not change during cleanup
  it 'is_offense_allowed? is independent of cleanup state' do
    gs = build_live_game_state(is_empath: true, construct_mode: true)
    allow(gs).to receive(:bleeding?).and_return(false)

    expect(gs.is_offense_allowed?).to be true
    gs.next_clean_up_step
    expect(gs.is_offense_allowed?).to be true
    gs.next_clean_up_step
    expect(gs.is_offense_allowed?).to be true
  end

  # BUG-FINDING: skip_last_kill should jump straight to clear_magic
  it 'skip_last_kill skips the kill phase entirely' do
    gs = build_live_game_state(skip_last_kill: true)
    allow(gs).to receive(:bleeding?).and_return(false)

    gs.next_clean_up_step
    expect(gs.finish_killing?).to be false
    expect(gs.finish_spell_casting?).to be true
  end

  # BUG-FINDING: calling next_clean_up_step past 'done' should not crash
  it 'next_clean_up_step past done is a no-op' do
    gs = build_live_game_state
    allow(gs).to receive(:bleeding?).and_return(false)

    5.times { gs.next_clean_up_step }
    expect(gs.done_cleaning_up?).to be true

    expect { gs.next_clean_up_step }.not_to raise_error
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_bug_fixes_spec.rb
# ###################################################################

# ===========================================================================
# SetupProcess#last_stance -- nil guard for Flags['last-stance']
# ===========================================================================
RSpec.describe SetupProcess do
  def build_setup_process
    SetupProcess.allocate
  end

  # A fired flag holds the MatchData from its registered regex, NOT a String or
  # Array: DRParser.check_events does `Flags.flags[key] = server_string.match(regex)`.
  # last_stance reads Flags['last-stance'] by named capture (:evasion, :parry,
  # :shield, :spare), so the fixture has to be a real MatchData with those
  # captures. We extract the exact regex the script registers so a capture-name
  # drift between Flags.add('last-stance', ...) and last_stance fails here
  # instead of shipping a script that silently reads all zeros.
  def registered_last_stance_regex
    filepath = File.join(File.dirname(__FILE__), '..', 'combat-trainer.lic')
    line = File.readlines(filepath).find { |l| l.include?("Flags.add('last-stance'") }
    raise "Flags.add('last-stance', ...) not found in combat-trainer.lic" unless line

    eval(line[%r{Flags\.add\('last-stance',\s*(/.*/)\)}, 1])
  end

  # Build the MatchData production would store for the given stance percentages
  # by matching a real game line against the registered regex.
  def last_stance_flag(evasion:, parry:, shield:, spare:)
    line = "Setting your Evasion stance to #{evasion}%, your Parry stance to #{parry}%, " \
           "your Shield stance to #{shield}%.  You have #{spare} stance points left."
    line.match(registered_last_stance_regex) ||
      raise("sample stance line did not match the registered regex: #{line.inspect}")
  end

  describe '#last_stance' do
    context 'when the flag has never fired (registered default is false)' do
      it 'returns a zeroed stance hash instead of indexing false' do
        Flags['last-stance'] = false
        instance = build_setup_process

        result = instance.send(:last_stance)

        expect(result).to eq({ 'EVASION' => 0, 'PARRY' => 0, 'SHIELD' => 0, 'SPARE' => 0 })
      end
    end

    context 'when the flag was cleared to nil' do
      it 'returns a zeroed stance hash instead of raising NoMethodError' do
        Flags['last-stance'] = nil
        instance = build_setup_process

        result = instance.send(:last_stance)

        expect(result).to eq({ 'EVASION' => 0, 'PARRY' => 0, 'SHIELD' => 0, 'SPARE' => 0 })
      end
    end

    context 'when the flag holds a fired stance MatchData' do
      it 'parses each named capture into an integer percentage' do
        Flags['last-stance'] = last_stance_flag(evasion: 80, parry: 60, shield: 40, spare: 20)
        instance = build_setup_process

        result = instance.send(:last_stance)

        expect(result).to eq({ 'EVASION' => 80, 'PARRY' => 60, 'SHIELD' => 40, 'SPARE' => 20 })
      end
    end

    context 'when a fired stance MatchData is all zeros' do
      it 'returns all zeros via the parse path, not the unfired-flag guard' do
        Flags['last-stance'] = last_stance_flag(evasion: 0, parry: 0, shield: 0, spare: 0)
        instance = build_setup_process

        result = instance.send(:last_stance)

        expect(result).to eq({ 'EVASION' => 0, 'PARRY' => 0, 'SHIELD' => 0, 'SPARE' => 0 })
      end
    end
  end
end

# ===========================================================================
# ManipulateProcess#manipulate -- id-based targeting (no ordinals)
#
# Duplicate same-noun mobs are told apart by their stable <crtrStatus> id,
# so the old $ORDINALS "second kobold" disambiguation is gone: every
# manipulate addresses '#<id>'.
# ===========================================================================
RSpec.describe ManipulateProcess do
  def build_manipulate_process(**overrides)
    instance = ManipulateProcess.allocate
    defaults = {
      threshold: 5,
      manip_to_train: false,
      last_manip: Time.now - 200,
      ignored_npcs: [],
      targets: []
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def build_game_state(**attrs)
    state = instance_double(GameState, { danger: false, construct_mode?: false }.merge(attrs))
    allow(state).to receive(:construct?).and_return(false)
    allow(state).to receive(:construct)
    state
  end

  def creature(id:, noun: 'rat', name: 'a giant rat')
    Lich::DragonRealms::CreatureInstance.new(id, noun, name)
  end

  describe '#manipulate' do
    before(:each) do
      allow(DRC).to receive(:bput).and_return('You attempt to empathically manipulate')
    end

    context 'when all creatures have different nouns' do
      it 'targets each creature by its id' do
        game_state = build_game_state
        instance = build_manipulate_process(
          threshold: 3,
          targets: [creature(id: 11, noun: 'rat'), creature(id: 22, noun: 'kobold'), creature(id: 33, noun: 'goblin')]
        )

        instance.send(:manipulate, game_state)

        expect(DRC).to have_received(:bput).with('manipulate friendship #11', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #22', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #33', any_args)
      end
    end

    context 'when multiple creatures share the same noun' do
      it 'tells them apart by distinct id, with no ordinal prefixes' do
        game_state = build_game_state
        instance = build_manipulate_process(
          threshold: 3,
          targets: [creature(id: 11, noun: 'rat'), creature(id: 12, noun: 'rat'), creature(id: 13, noun: 'rat')]
        )

        instance.send(:manipulate, game_state)

        expect(DRC).to have_received(:bput).with('manipulate friendship #11', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #12', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #13', any_args)
        expect(DRC).not_to have_received(:bput).with(/first|second|third/, any_args)
      end
    end

    context 'when a creature is a construct' do
      it 'skips it by noun and manipulates the rest by id' do
        game_state = build_game_state
        allow(game_state).to receive(:construct?).with('golem').and_return(true)
        allow(game_state).to receive(:construct?).with('rat').and_return(false)

        instance = build_manipulate_process(
          threshold: 2,
          targets: [creature(id: 11, noun: 'golem'), creature(id: 22, noun: 'rat')]
        )

        instance.send(:manipulate, game_state)

        expect(DRC).not_to have_received(:bput).with('manipulate friendship #11', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #22', any_args)
      end
    end

    context 'when threshold limits the number of manipulations' do
      it 'stops after reaching the threshold' do
        game_state = build_game_state
        instance = build_manipulate_process(
          threshold: 2,
          targets: [creature(id: 11, noun: 'rat'), creature(id: 12, noun: 'rat'), creature(id: 13, noun: 'rat')]
        )

        instance.send(:manipulate, game_state)

        expect(DRC).to have_received(:bput).with('manipulate friendship #11', any_args)
        expect(DRC).to have_received(:bput).with('manipulate friendship #12', any_args)
        expect(DRC).not_to have_received(:bput).with('manipulate friendship #13', any_args)
      end
    end

    context 'during the name-less crtrStatus window' do
      # An id can arrive before its noun. We still manipulate it by id, and
      # never construct-mark a nil noun.
      it 'manipulates a nil-noun creature by id and does not construct-mark it' do
        game_state = build_game_state
        allow(DRC).to receive(:bput).and_return('does not seem to have a life essence')

        instance = build_manipulate_process(
          threshold: 1,
          targets: [creature(id: 55, noun: nil, name: nil)]
        )

        instance.send(:manipulate, game_state)

        expect(DRC).to have_received(:bput).with('manipulate friendship #55', any_args)
        expect(game_state).not_to have_received(:construct)
      end
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_safety_spec.rb
# ###################################################################

# ===================================================================
# CTChildScript -- scripts combat-trainer runs and waits on
# ===================================================================
# combat-trainer ran tendme, locksmithing,
# heal-remedy and yiamura through DRC.wait_for_script_to_complete, which
# starts them with start_script: unparented, so a script left running when
# combat-trainer was killed carried on without it. CTChildScript.run starts
# each with Script.start_child, so it is combat-trainer's child and Lich stops
# it when combat-trainer dies (lich-5 v5.25.1 script.rb __stop_children,
# covered by lich-5's own lifecycle specs) and, from Lich 5.26.0, pauses it
# while combat-trainer is paused (Script#pause, covered by lich-5's specs).
RSpec.describe CTChildScript do
  describe '.run' do
    before(:each) { allow(described_class).to receive(:pause) }

    # Lich passes a pause on only to the children a script started with
    # Script.start_child (or registered); a script started with Script.start,
    # Script.run, start_script or DRC.wait_for_script_to_complete (start_script
    # in Lich 5.26.0) has no parent, so it would keep running while
    # combat-trainer is paused.
    it 'starts the script with Script.start_child alone, the start Lich pauses along with combat-trainer' do
      allow(Script).to receive(:start_child).with('heal-remedy', 'quick "two words"').and_return(double('Script', running?: false))
      allow(Script).to receive(:start)
      allow(Script).to receive(:run)
      allow(DRC).to receive(:wait_for_script_to_complete)
      started_before = $started_scripts.dup

      described_class.run('heal-remedy', ['quick', 'two words'])

      expect(Script).to have_received(:start_child).with('heal-remedy', 'quick "two words"').once
      expect(Script).not_to have_received(:start)
      expect(Script).not_to have_received(:run)
      expect(DRC).not_to have_received(:wait_for_script_to_complete)
      expect($started_scripts).to eq(started_before)
    end

    it "starts the script as combat-trainer's child, not with start_script, and returns it once it ended" do
      child = double('Script', running?: false)
      allow(Script).to receive(:start_child).with('heal-remedy', 'quick override').and_return(child)
      started_before = $started_scripts.dup

      result = described_class.run('heal-remedy', %w[quick override])

      expect(result).to be(child)
      expect(Script).to have_received(:start_child).with('heal-remedy', 'quick override')
      expect($started_scripts).to eq(started_before)
    end

    it 'starts a script with no arguments with an empty argument string' do
      allow(Script).to receive(:start_child).and_return(double('Script', running?: false))

      described_class.run('tendme')

      expect(Script).to have_received(:start_child).with('tendme', '')
    end

    it 'passes an argument holding whitespace in double quotes, so it stays one argument' do
      allow(Script).to receive(:start_child).and_return(double('Script', running?: false))

      described_class.run('yiamura', ['raise', 'two words', 3])

      expect(Script).to have_received(:start_child).with('yiamura', 'raise "two words" 3')
    end

    it 'says which script is missing before trying to start it' do
      allow(Script).to receive(:start_child).and_return(nil)
      allow(DRC).to receive(:verify_script).and_call_original
      allow(Lich::Messaging).to receive(:msg)

      described_class.run('no-such-script')

      expect(DRC).to have_received(:verify_script).with('no-such-script').ordered
      expect(Script).to have_received(:start_child).ordered
      expect(Lich::Messaging).to have_received(:msg).with('bold', "DRC: Failed to find a script named 'no-such-script'")
    end

    it 'waits two seconds, then half a second at a time, while the child itself still runs' do
      child = double('Script')
      allow(child).to receive(:running?).and_return(true, true, false)
      allow(Script).to receive(:start_child).and_return(child)
      pauses = []
      allow(described_class).to receive(:pause) { |secs| pauses << secs }

      described_class.run('locksmithing', ['once'])

      expect(pauses).to eq([2, 0.5, 0.5])
      expect(child).to have_received(:running?).exactly(3).times
    end

    # A child of a hidden combat-trainer is hidden too, and Script.running
    # leaves hidden scripts out, so the wait must ask the child itself.
    it 'waits on the child handle, not on the Script.running list' do
      child = double('Script')
      allow(child).to receive(:running?).and_return(true, false)
      allow(Script).to receive(:start_child).and_return(child)
      allow(Script).to receive(:running).and_return([])

      described_class.run('tendme')

      expect(child).to have_received(:running?).twice
      expect(Script).not_to have_received(:running)
    end

    it 'returns nil without waiting when Lich does not start the script' do
      allow(Script).to receive(:start_child).with('locksmithing', 'once').and_return(nil)

      result = described_class.run('locksmithing', ['once'])

      expect(result).to be_nil
      expect(described_class).not_to have_received(:pause)
    end

    # The wait must not rescue what is raised while it waits: an exception
    # out of the child's running? check reaches the caller, and nothing was
    # started outside the parent/child link.
    it 'does not swallow an exception raised during the wait, with the script started only as its child' do
      child = double('Script')
      allow(child).to receive(:running?).and_raise(Interrupt, 'raised while waiting on tendme')
      allow(Script).to receive(:start_child).with('tendme', '').and_return(child)
      started_before = $started_scripts.dup

      expect { described_class.run('tendme') }.to raise_error(Interrupt)

      expect(Script).to have_received(:start_child).with('tendme', '')
      expect($started_scripts).to eq(started_before)
    end

    # combat-trainer killed mid-wait: Lich kills its worker threads with
    # Thread#kill (lich-5 v5.25.1 script.rb __run_kill_cleanup), which no
    # rescue sees, then stops its children itself (__stop_children). The
    # wait ends there: it asks the child nothing more and returns nothing.
    it 'stops waiting when a kill ends the thread it waits on' do
      child = double('Script')
      waiting = Queue.new
      checks = 0
      allow(child).to receive(:running?) do
        checks += 1
        waiting << true if checks == 2
        true
      end
      allow(described_class).to receive(:pause) { sleep if checks >= 2 }
      allow(Script).to receive(:start_child).with('tendme', '').and_return(child)
      started_before = $started_scripts.dup
      result = :not_returned

      worker = Thread.new { result = described_class.run('tendme') }
      waiting.pop
      worker.kill
      worker.join

      expect(worker.alive?).to be(false)
      expect(result).to eq(:not_returned)
      expect(checks).to eq(2)
      expect($started_scripts).to eq(started_before)
    end
  end

  describe 'callers' do
    before(:each) { ct_setup }

    it "AbilityProcess raises the yiamura as combat-trainer's child" do
      ability = AbilityProcess.allocate
      ability.instance_variable_set(:@yiamura_exists, true)
      UserVars.yiamura = {}
      allow(DRCI).to receive(:exists?).with('yiamura').and_return(true)
      allow(Script).to receive(:start_child).and_return(nil)

      ability.send(:check_yiamura)

      expect(Script).to have_received(:start_child).with('yiamura', 'raise')
    end

    it "TrainerProcess runs Locksmithing as combat-trainer's child" do
      trainer = TrainerProcess.allocate
      game_state = instance_double(GameState, danger: false)
      allow(trainer).to receive(:select_ability).with(game_state).and_return('Locksmithing')
      allow(trainer).to receive(:waitrt?)
      allow(Script).to receive(:start_child).and_return(nil)

      trainer.execute(game_state)

      expect(Script).to have_received(:start_child).with('locksmithing', 'once')
    end
  end
end

RSpec.describe SafetyProcess do
  # The original safety spec seeded $HUNTING_BUDDY/$COMBAT_TRAINER and reset
  # known_spells in its own RSpec.configure before(:each). ct_setup is a
  # superset of that, so we use it here to preserve the same per-example state.
  before(:each) { ct_setup }

  def build_safety_process(**overrides)
    instance = SafetyProcess.allocate
    defaults = {
      equipment_manager: double('EquipmentManager'),
      health_threshold: 20,
      stop_on_bleeding: true,
      safety_exit_on_bleeding: false,
      safety_exit_when_stunned: false,
      safety_concentration_minimum: nil,
      safety_escape_health_threshold: nil
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def build_game_state(**attrs)
    defaults = {
      danger: false,
      retreating?: false,
      cleaning_up?: false,
      finish_killing?: false,
      hidden_after_vanish?: false
    }
    state = instance_double(GameState, defaults.merge(attrs))
    allow(state).to receive(:danger=)
    allow(state).to receive(:note_vanish_escape)
    state
  end

  # A real SafetyProcess, so the matchers under test are the ones initialize registers.
  # Health threshold 20 and no Vanish, stun or concentration settings, so a tick at
  # full health runs straight to the housekeeping steps.
  def registered_safety_process(equipment_manager: double('EquipmentManager'))
    allow(DRC).to receive(:message)
    settings = OpenStruct.new(
      health_threshold: 20, stop_hunting_if_bleeding: true, safety_exit_on_bleeding: false,
      safety_exit_when_stunned: false, safety_concentration_minimum: nil, safety_escape_health_threshold: nil
    )
    SafetyProcess.new(settings, equipment_manager)
  end

  # Seeds what the bail-out chain reads (not bleeding or stunned, full health and
  # concentration, Vanish answering) for an example to change. The housekeeping
  # after the chain runs for real: with no flag set it does nothing, and at full
  # health it neither exits nor retreats.
  def stub_post_safety(instance)
    allow(instance).to receive(:bleeding?).and_return(false)
    allow(instance).to receive(:stunned?).and_return(false)
    DRStats.health = 100
    DRStats.concentration = 100
    allow(DRCA).to receive(:activate_khri?).and_return(true)
  end

  # DAMP helper: build a SafetyProcess, stub the post-safety tail, seed the exact
  # game-state the safety branches read, then run one execute tick. Returns the
  # instance so a caller can assert on the $HUNTING_BUDDY / $COMBAT_TRAINER doubles.
  # Every scenario reads as one line: `run_safety_tick(bleeding: true, active_spells: { 'Heal' => 5 }, health: 80)`.
  def run_safety_tick(bleeding: false, stunned: false, health: 100, concentration: 100,
                      active_spells: {}, **process_overrides)
    instance = build_safety_process(**process_overrides)
    stub_post_safety(instance)
    allow(instance).to receive(:bleeding?).and_return(bleeding)
    allow(instance).to receive(:stunned?).and_return(stunned)
    DRStats.health = health
    DRStats.concentration = concentration
    DRSpells._set_active_spells(active_spells)
    instance.execute(build_game_state)
    instance
  end

  describe '#execute' do
    # Readable assertion pairs. A "stop" means BOTH the parent hunt loop and the
    # combat-trainer itself are told to stop; a "continue" means neither is.
    def expect_hunt_stopped
      expect($HUNTING_BUDDY).to have_received(:stop_hunting)
      expect($COMBAT_TRAINER).to have_received(:stop)
    end

    def expect_hunt_continued
      expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
      expect($COMBAT_TRAINER).not_to have_received(:stop)
    end

    # The bug: stop_hunting_if_bleeding was gated behind an unreliable tend-failure
    # counter, so it never reliably stopped the hunt. It now stops as soon as we are
    # bleeding (default-on), unless a heal-over-time spell is tending us and vitality
    # is still healthy -- see the heal-over-time block below.
    describe 'stop_hunting_if_bleeding' do
      it 'stops the hunt as soon as bleeding with no heal-over-time active' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true)
        expect_hunt_stopped
      end

      it 'does not stop when not bleeding' do
        run_safety_tick(stop_on_bleeding: true, bleeding: false)
        expect_hunt_continued
      end

      it 'does not stop when the setting is disabled, even while bleeding' do
        run_safety_tick(stop_on_bleeding: false, safety_exit_on_bleeding: false, bleeding: true)
        expect_hunt_continued
      end

      it 'does not raise when run standalone without hunting-buddy' do
        $HUNTING_BUDDY = nil # combat-trainer is often run on its own
        expect { run_safety_tick(stop_on_bleeding: true, bleeding: true) }.not_to raise_error
        expect($COMBAT_TRAINER).to have_received(:stop)
        expect(displayed_messages).not_to include(a_string_matching(/stop_hunting raised/))
      end
    end

    # Finding #2: an active heal-over-time (Devour/Heal/Regenerate) tends the bleed for
    # us, so a bleed alone must NOT end the hunt -- only a bleed *plus* low vitality
    # (DRStats.health below safety_escape_health_threshold, default 80) should.
    describe 'stop_hunting_if_bleeding with an active heal-over-time' do
      %w[Devour Heal Regenerate].each do |hot|
        it "keeps hunting while #{hot} is active and vitality is healthy" do
          run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100, active_spells: { hot => 20 })
          expect_hunt_continued
        end

        it "still stops when #{hot} is active but vitality is below the 80 floor" do
          run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 50, active_spells: { hot => 20 })
          expect_hunt_stopped
        end
      end

      it 'treats multiple simultaneous heal-over-times the same as one' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100,
                        active_spells: { 'Heal' => 20, 'Regenerate' => 20 })
        expect_hunt_continued
      end

      it 'is not suppressed by an unrelated active spell' do
        # A random buff must not be mistaken for a heal-over-time.
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100, active_spells: { 'Heroism' => 20 })
        expect_hunt_stopped
      end

      # Boundary: the gate is `health < threshold`, so exactly-at-threshold keeps hunting.
      it 'keeps hunting at exactly the 80 vitality floor' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 80, active_spells: { 'Heal' => 20 })
        expect_hunt_continued
      end

      it 'stops one point below the 80 vitality floor' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 79, active_spells: { 'Heal' => 20 })
        expect_hunt_stopped
      end

      # A non-thief with a custom safety_escape_health_threshold uses that value as the
      # floor (the Thief/Vanish branch above is skipped for non-thieves), not the 80 default.
      it 'honors a custom safety_escape_health_threshold as the floor' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 50,
                        safety_escape_health_threshold: 40, active_spells: { 'Heal' => 20 })
        expect_hunt_continued # 50 >= 40, HoT keeps up

        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 39,
                        safety_escape_health_threshold: 40, active_spells: { 'Heal' => 20 })
        expect_hunt_stopped # 39 < 40
      end

      it 'never stops on bleed when the setting is disabled, even at low vitality with a heal-over-time' do
        run_safety_tick(stop_on_bleeding: false, safety_exit_on_bleeding: false,
                        bleeding: true, health: 10, active_spells: { 'Heal' => 20 })
        expect_hunt_continued
      end
    end

    # Guards the elsif ordering my new branch sits inside: the ;tendme fallback must
    # remain reachable when we are NOT stopping, and must be pre-empted when we are.
    describe 'tend (;tendme) fallback reachability' do
      it 'attempts to tend bleeders when not stopping and no heal-over-time is active' do
        allow(DRCH).to receive(:has_tendable_bleeders?).and_return(true)
        allow(Script).to receive(:start_child).and_return(nil)

        run_safety_tick(stop_on_bleeding: false, safety_exit_on_bleeding: false, bleeding: true)

        expect(Script).to have_received(:start_child).with('tendme', '')
      end

      it 'does not tend while a heal-over-time is handling the bleed' do
        allow(DRCH).to receive(:has_tendable_bleeders?).and_return(true)
        allow(Script).to receive(:start_child).and_return(nil)

        # HoT active, vitality healthy: no stop AND no tend -- the HoT owns the bleed.
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100, active_spells: { 'Heal' => 20 })

        expect(Script).not_to have_received(:start_child)
        expect_hunt_continued
      end

      it 'stops instead of tending when stop_on_bleeding pre-empts the fallback' do
        allow(DRCH).to receive(:has_tendable_bleeders?).and_return(true)
        allow(Script).to receive(:start_child).and_return(nil)

        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100)

        expect(Script).not_to have_received(:start_child)
        expect_hunt_stopped
      end
    end

    # Adversarial: my branch must not jump ahead of higher-priority safety branches,
    # and those branches must still fire in cases where my branch would NOT stop.
    describe 'stop_hunting_if_bleeding branch precedence' do
      # Non-theater precedence test: pick the exact state where the bleed branches do
      # NOT stop (heal-over-time active + healthy vitality). If concentration did not
      # take precedence / fire independently, nothing would stop the hunt here.
      it 'still stops for low concentration even when a heal-over-time suppresses the bleed stop' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100,
                        active_spells: { 'Heal' => 20 },
                        safety_concentration_minimum: 10, concentration: 5)
        expect_hunt_stopped
        expect(displayed_messages).to include(a_string_matching(/Concentration below/))
      end

      it 'yields to the Thief Vanish escape when bleeding' do
        DRStats.guild = 'Thief'
        DRSpells._set_known_spells({ 'Vanish' => true })

        run_safety_tick(stop_on_bleeding: true, bleeding: true, safety_escape_health_threshold: 90)

        expect(DRCA).to have_received(:activate_khri?).with(false, 'Vanish')
        expect_hunt_stopped
      end

      it 'lets a Thief Vanish outrank the concentration halt when in danger' do
        DRStats.guild = 'Thief'
        DRSpells._set_known_spells({ 'Vanish' => true })
        # Low concentration AND bleeding: escape (Vanish) should win over the plain halt.
        run_safety_tick(stop_on_bleeding: true, bleeding: true, safety_escape_health_threshold: 90,
                        safety_concentration_minimum: 10, concentration: 5)

        expect(DRCA).to have_received(:activate_khri?).with(false, 'Vanish')
        expect_hunt_stopped
      end

      it 'still halts a Thief on low concentration alone (no escape-worthy danger)' do
        DRStats.guild = 'Thief'
        DRSpells._set_known_spells({ 'Vanish' => true })
        # Healthy and not bleeding/stunned: should_vanish? is false, so concentration halts.
        run_safety_tick(safety_escape_health_threshold: 90, safety_concentration_minimum: 10,
                        concentration: 5, health: 100)

        expect(DRCA).not_to have_received(:activate_khri?)
        expect_hunt_stopped
        expect(displayed_messages).to include(a_string_matching(/Concentration below/))
      end
    end

    # Once a stop is decided the combat loop runs a multi-tick cleanup; the safety chain must
    # not keep firing (re-echoing / re-Vanishing) during it, but housekeeping should continue.
    describe 'during cleanup' do
      it 'skips the bail-out chain so it does not re-stop each tick' do
        instance = build_safety_process(stop_on_bleeding: true)
        stub_post_safety(instance)
        allow(instance).to receive(:bleeding?).and_return(true)

        instance.execute(build_game_state(cleaning_up?: true))

        expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
        expect($COMBAT_TRAINER).not_to have_received(:stop)
      end
    end

    # Finding #6: the two stop reasons must be distinguishable in the log -- a plain
    # bleed vs. a bleed that only stopped because vitality fell under an active HoT.
    describe 'stop_hunting_if_bleeding echo messages' do
      it 'names a plain bleed stop' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 100)
        expect(displayed_messages).to include(a_string_matching(/Bleeding\. Stopping hunt/))
      end

      it 'names the low-vitality-under-heal-over-time stop distinctly' do
        run_safety_tick(stop_on_bleeding: true, bleeding: true, health: 50, active_spells: { 'Heal' => 20 })
        expect(displayed_messages).to include(a_string_matching(/vitality below 80 despite an active heal-over-time/))
      end
    end

    describe 'safety_concentration_minimum' do
      it 'stops hunt when concentration drops below minimum' do
        instance = build_safety_process(safety_concentration_minimum: 10)
        stub_post_safety(instance)
        DRStats.concentration = 5
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).to have_received(:stop_hunting)
      end

      it 'does not stop hunt when concentration is above minimum' do
        instance = build_safety_process(safety_concentration_minimum: 10)
        stub_post_safety(instance)
        DRStats.concentration = 50
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
      end

      it 'is disabled when nil' do
        DRStats.concentration = 0
        instance = build_safety_process(safety_concentration_minimum: nil)
        stub_post_safety(instance)
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
      end
    end

    describe 'safety_escape_health_threshold (Thief Vanish)' do
      before(:each) do
        DRStats.guild = 'Thief'
        DRSpells._set_known_spells({ 'Vanish' => true })
      end

      it 'activates Vanish and stops hunt when health is below threshold' do
        instance = build_safety_process(safety_escape_health_threshold: 90)
        stub_post_safety(instance)
        DRStats.health = 85
        game_state = build_game_state

        instance.execute(game_state)

        expect(DRCA).to have_received(:activate_khri?).with(false, "Vanish")
        expect($HUNTING_BUDDY).to have_received(:stop_hunting)
      end

      it 'activates Vanish when bleeding' do
        DRStats.health = 100
        instance = build_safety_process(safety_escape_health_threshold: 90)
        stub_post_safety(instance)
        allow(instance).to receive(:bleeding?).and_return(true)
        game_state = build_game_state

        instance.execute(game_state)

        expect(DRCA).to have_received(:activate_khri?).with(false, "Vanish")
      end

      it 'does not fire for non-Thieves' do
        instance = build_safety_process(safety_escape_health_threshold: 90)
        stub_post_safety(instance)
        DRStats.guild = 'Ranger'
        DRStats.health = 50
        game_state = build_game_state

        instance.execute(game_state)

        expect(DRCA).not_to have_received(:activate_khri?)
      end

      it 'does not fire if Thief does not know Vanish' do
        instance = build_safety_process(safety_escape_health_threshold: 90)
        stub_post_safety(instance)
        DRSpells._set_known_spells({})
        DRStats.health = 50
        game_state = build_game_state

        instance.execute(game_state)

        expect(DRCA).not_to have_received(:activate_khri?)
      end

      it 'is disabled when nil' do
        instance = build_safety_process(safety_escape_health_threshold: nil)
        stub_post_safety(instance)
        DRStats.health = 10
        game_state = build_game_state

        instance.execute(game_state)

        expect(DRCA).not_to have_received(:activate_khri?)
      end
    end

    # DEPRECATED setting. It historically bundled bleed-stop with the stunned-at-low-health
    # exit; those are now stop_hunting_if_bleeding and safety_exit_when_stunned. It is still
    # honored (drives both) and now warns at construction. These cases pin that legacy path.
    describe 'safety_exit_on_bleeding (deprecated)' do
      it 'stops hunt when bleeding and setting is true' do
        # Disable stop_on_bleeding so only safety_exit_on_bleeding can drive the stop --
        # otherwise this passes even if safety_exit_on_bleeding were ignored.
        instance = build_safety_process(safety_exit_on_bleeding: true, stop_on_bleeding: false)
        stub_post_safety(instance)
        allow(instance).to receive(:bleeding?).and_return(true)
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).to have_received(:stop_hunting)
      end

      # The heal-over-time grace is shared: safety_exit_on_bleeding honors it too, not just
      # stop_hunting_if_bleeding. stop_on_bleeding is disabled here so only the
      # safety_exit_on_bleeding path can drive the decision.
      it 'keeps hunting on a bleed a heal-over-time is tending at healthy vitality' do
        run_safety_tick(safety_exit_on_bleeding: true, stop_on_bleeding: false,
                        bleeding: true, health: 100, active_spells: { 'Heal' => 20 })
        expect_hunt_continued
      end

      it 'stops on a bleed when a heal-over-time is active but vitality is below the floor' do
        run_safety_tick(safety_exit_on_bleeding: true, stop_on_bleeding: false,
                        bleeding: true, health: 50, active_spells: { 'Heal' => 20 })
        expect_hunt_stopped
      end

      it 'stops on a bleed with no heal-over-time active' do
        run_safety_tick(safety_exit_on_bleeding: true, stop_on_bleeding: false, bleeding: true)
        expect_hunt_stopped
      end

      it 'stops hunt when stunned with low health' do
        instance = build_safety_process(safety_exit_on_bleeding: true)
        stub_post_safety(instance)
        DRStats.health = 70
        allow(instance).to receive(:stunned?).and_return(true)
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).to have_received(:stop_hunting)
      end

      it 'does not stop hunt when stunned with high health' do
        instance = build_safety_process(safety_exit_on_bleeding: true)
        stub_post_safety(instance)
        DRStats.health = 95
        allow(instance).to receive(:stunned?).and_return(true)
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
      end

      it 'does not fire when setting is false' do
        # stop_on_bleeding also stops on bleeding, so disable it too to isolate this case.
        instance = build_safety_process(safety_exit_on_bleeding: false, stop_on_bleeding: false)
        stub_post_safety(instance)
        allow(instance).to receive(:bleeding?).and_return(true)
        game_state = build_game_state

        instance.execute(game_state)

        expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
      end

      it 'prints a deprecation notice at construction when set' do
        allow(DRC).to receive(:message)
        settings = OpenStruct.new(
          health_threshold: 20, stop_hunting_if_bleeding: false, safety_exit_on_bleeding: true,
          safety_exit_when_stunned: false, safety_concentration_minimum: nil, safety_escape_health_threshold: nil
        )

        SafetyProcess.new(settings, double('EquipmentManager'))

        expect(DRC).to have_received(:message).with(/safety_exit_on_bleeding.*deprecated/)
      end

      it 'does not warn when the deprecated setting is unset' do
        allow(DRC).to receive(:message)
        settings = OpenStruct.new(
          health_threshold: 20, stop_hunting_if_bleeding: true, safety_exit_on_bleeding: false,
          safety_exit_when_stunned: false, safety_concentration_minimum: nil, safety_escape_health_threshold: nil
        )

        SafetyProcess.new(settings, double('EquipmentManager'))

        expect(DRC).not_to have_received(:message).with(/deprecated/)
      end
    end

    # REMOVED setting: the untendable tend-failure counter is gone; profiles that still set
    # safety_untendable_threshold get a one-time notice at construction rather than silence.
    describe 'safety_untendable_threshold (removed)' do
      it 'warns that it has been removed when still set' do
        allow(DRC).to receive(:message)
        settings = OpenStruct.new(
          health_threshold: 20, stop_hunting_if_bleeding: true, safety_exit_on_bleeding: false,
          safety_exit_when_stunned: false, safety_concentration_minimum: nil,
          safety_escape_health_threshold: nil, safety_untendable_threshold: 1
        )

        SafetyProcess.new(settings, double('EquipmentManager'))

        expect(DRC).to have_received(:message).with(/safety_untendable_threshold.*removed/)
      end

      it 'does not warn when it is unset' do
        allow(DRC).to receive(:message)
        settings = OpenStruct.new(
          health_threshold: 20, stop_hunting_if_bleeding: true, safety_exit_on_bleeding: false,
          safety_exit_when_stunned: false, safety_concentration_minimum: nil, safety_escape_health_threshold: nil
        )

        SafetyProcess.new(settings, double('EquipmentManager'))

        expect(DRC).not_to have_received(:message).with(/safety_untendable_threshold/)
      end
    end

    # The stun half of the old safety_exit_on_bleeding, now its own opt-in. Stun-only:
    # it must never react to a bleed.
    describe 'safety_exit_when_stunned' do
      it 'stops when stunned at low vitality' do
        run_safety_tick(safety_exit_when_stunned: true, safety_exit_on_bleeding: false,
                        stop_on_bleeding: false, stunned: true, health: 70)
        expect_hunt_stopped
      end

      it 'does not stop when stunned at healthy vitality' do
        run_safety_tick(safety_exit_when_stunned: true, safety_exit_on_bleeding: false,
                        stop_on_bleeding: false, stunned: true, health: 95)
        expect_hunt_continued
      end

      it 'does not stop on a bleed -- it is a stun-only exit' do
        run_safety_tick(safety_exit_when_stunned: true, safety_exit_on_bleeding: false,
                        stop_on_bleeding: false, bleeding: true, stunned: false, health: 50)
        expect_hunt_continued
      end
    end

    # Unit coverage for the extracted bail-out predicates (see #execute). These call the
    # private predicates directly so each decision is pinned independently of dispatch order.
    describe 'bail-out predicates' do
      def predicate(instance, name)
        instance.send(name)
      end

      describe '#concentration_too_low?' do
        it 'is true below the minimum' do
          instance = build_safety_process(safety_concentration_minimum: 10)
          DRStats.concentration = 5
          expect(predicate(instance, :concentration_too_low?)).to be_truthy
        end

        it 'is false at or above the minimum' do
          instance = build_safety_process(safety_concentration_minimum: 10)
          DRStats.concentration = 10
          expect(predicate(instance, :concentration_too_low?)).to be_falsey
        end

        it 'is disabled (falsey) when unset' do
          instance = build_safety_process(safety_concentration_minimum: nil)
          DRStats.concentration = 0
          expect(predicate(instance, :concentration_too_low?)).to be_falsey
        end

        it 'is disabled (falsey) at the default of 0, since concentration is never below 0' do
          instance = build_safety_process(safety_concentration_minimum: 0)
          DRStats.concentration = 0
          expect(predicate(instance, :concentration_too_low?)).to be_falsey
        end
      end

      describe '#should_vanish?' do
        before(:each) do
          DRStats.guild = 'Thief'
          DRSpells._set_known_spells({ 'Vanish' => true })
        end

        it 'is true for a Thief who knows Vanish and is bleeding' do
          instance = build_safety_process(safety_escape_health_threshold: 90)
          DRStats.health = 100
          allow(instance).to receive(:bleeding?).and_return(true)
          allow(instance).to receive(:stunned?).and_return(false)
          expect(predicate(instance, :should_vanish?)).to be_truthy
        end

        it 'is false for a non-Thief' do
          instance = build_safety_process(safety_escape_health_threshold: 90)
          DRStats.guild = 'Ranger'
          DRStats.health = 10
          allow(instance).to receive(:bleeding?).and_return(true)
          allow(instance).to receive(:stunned?).and_return(false)
          expect(predicate(instance, :should_vanish?)).to be_falsey
        end

        it 'is disabled (falsey) when the threshold is unset' do
          instance = build_safety_process(safety_escape_health_threshold: nil)
          DRStats.health = 10
          allow(instance).to receive(:bleeding?).and_return(true)
          allow(instance).to receive(:stunned?).and_return(false)
          expect(predicate(instance, :should_vanish?)).to be_falsey
        end
      end

      describe '#stunned_at_low_health?' do
        it 'is true when safety_exit_when_stunned and stunned below the floor' do
          instance = build_safety_process(safety_exit_when_stunned: true)
          DRStats.health = 70
          allow(instance).to receive(:stunned?).and_return(true)
          expect(predicate(instance, :stunned_at_low_health?)).to be_truthy
        end

        it 'is honored via the deprecated safety_exit_on_bleeding too' do
          instance = build_safety_process(safety_exit_when_stunned: false, safety_exit_on_bleeding: true)
          DRStats.health = 70
          allow(instance).to receive(:stunned?).and_return(true)
          expect(predicate(instance, :stunned_at_low_health?)).to be_truthy
        end

        it 'is false at healthy vitality' do
          instance = build_safety_process(safety_exit_when_stunned: true)
          DRStats.health = 95
          allow(instance).to receive(:stunned?).and_return(true)
          expect(predicate(instance, :stunned_at_low_health?)).to be_falsey
        end

        it 'is false when not stunned' do
          instance = build_safety_process(safety_exit_when_stunned: true)
          DRStats.health = 10
          allow(instance).to receive(:stunned?).and_return(false)
          expect(predicate(instance, :stunned_at_low_health?)).to be_falsey
        end
      end

      # bleeding_stop_reason returns nil (do not stop) or the stop message (stop, with the
      # wording matching the reason) -- one method covering both the decision and the text.
      describe '#bleeding_stop_reason' do
        def bleeding_instance(**overrides)
          instance = build_safety_process(**overrides)
          allow(instance).to receive(:bleeding?).and_return(true)
          instance
        end

        it 'is nil when no bleed-stop setting is enabled' do
          instance = bleeding_instance(stop_on_bleeding: false, safety_exit_on_bleeding: false)
          expect(predicate(instance, :bleeding_stop_reason)).to be_nil
        end

        it 'is nil when not bleeding' do
          instance = build_safety_process(stop_on_bleeding: true)
          allow(instance).to receive(:bleeding?).and_return(false)
          expect(predicate(instance, :bleeding_stop_reason)).to be_nil
        end

        it 'is a plain-bleed message when bleeding with no heal-over-time' do
          instance = bleeding_instance(stop_on_bleeding: true)
          DRSpells._set_active_spells({})
          expect(predicate(instance, :bleeding_stop_reason)).to match(/^Bleeding\. Stopping hunt/)
        end

        it 'is nil when a heal-over-time is tending at healthy vitality' do
          instance = bleeding_instance(stop_on_bleeding: true)
          DRStats.health = 100
          DRSpells._set_active_spells({ 'Heal' => 20 })
          expect(predicate(instance, :bleeding_stop_reason)).to be_nil
        end

        it 'is the low-vitality message when a heal-over-time is active but vitality is below the floor' do
          instance = bleeding_instance(stop_on_bleeding: true)
          DRStats.health = 50
          DRSpells._set_active_spells({ 'Heal' => 20 })
          expect(predicate(instance, :bleeding_stop_reason)).to match(/despite an active heal-over-time/)
        end
      end

      describe '#tend_bleeders?' do
        it 'is true when bleeding, tendme not running, and no heal-over-time' do
          instance = build_safety_process
          allow(instance).to receive(:bleeding?).and_return(true)
          DRSpells._set_active_spells({})
          expect(predicate(instance, :tend_bleeders?)).to be_truthy
        end

        it 'is false while a heal-over-time is active' do
          instance = build_safety_process
          allow(instance).to receive(:bleeding?).and_return(true)
          DRSpells._set_active_spells({ 'Heal' => 20 })
          expect(predicate(instance, :tend_bleeders?)).to be_falsey
        end

        it 'is false while tendme is already running' do
          instance = build_safety_process
          allow(instance).to receive(:bleeding?).and_return(true)
          DRSpells._set_active_spells({})
          $running_scripts << 'tendme'
          expect(predicate(instance, :tend_bleeders?)).to be_falsey
        end
      end

      describe '#stop_hunt' do
        it 'echoes the message and stops both hunt and combat-trainer, naming the reason to both' do
          instance = build_safety_process
          instance.send(:stop_hunt, 'Reason here.', reason: :ct_concentration)
          expect(displayed_messages).to include('Reason here.')
          expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_concentration)
          expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: false, reason: :ct_concentration)
        end

        it 'stops without echoing when no message is given' do
          instance = build_safety_process
          instance.send(:stop_hunt, reason: :ct_vanish)
          expect(displayed_messages).to be_empty
          expect($COMBAT_TRAINER).to have_received(:stop)
        end

        it 'does not raise when run standalone (nil hunting-buddy)' do
          $HUNTING_BUDDY = nil
          instance = build_safety_process
          expect { instance.send(:stop_hunt, 'x', reason: :bleeding) }.not_to raise_error
          expect($COMBAT_TRAINER).to have_received(:stop)
          expect(displayed_messages).to eq(['x'])
        end

        it 'requires a reason, so no safety stop goes out unnamed' do
          instance = build_safety_process

          expect { instance.send(:stop_hunt, 'x') }.to raise_error(ArgumentError, /missing keyword: :reason/)
          expect($HUNTING_BUDDY).not_to have_received(:stop_hunting)
        end

        it 'stops combat-trainer as a halt by default, stop(emergency: false), which keeps the last kill' do
          instance = build_safety_process

          instance.send(:stop_hunt, 'Concentration below 50. Stopping hunt.', reason: :ct_concentration)

          expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: false, reason: :ct_concentration)
        end

        it 'passes emergency: true through to combat-trainer for an escape stop' do
          instance = build_safety_process

          instance.send(:stop_hunt, 'Stunned with low health. Stopping hunt.', reason: :ct_stunned, emergency: true)

          expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: true, reason: :ct_stunned)
        end
      end
    end
  end

  # Every tick ends with the same housekeeping, whatever the bail-out chain decided:
  # 'exit' below health_threshold, standing up, the flag-driven recoveries and dodges,
  # then the danger retreats. These run it for real, on a SafetyProcess that initialize
  # built, with none of its own steps stubbed. The bleeding, blood mite and engaged
  # lines go through the real matchers; the engaged line is from game logs, the blood
  # mite line is the wording the matcher expects.
  describe 'the housekeeping at the end of #execute' do
    include GameLineFeed

    before(:each) do
      DRStats.health = 100
      allow(DRC).to receive(:fix_standing)
      allow(DRC).to receive(:retreat)
      allow(Script).to receive(:start_child).and_return(nil)
    end

    # build_game_state with a danger reader that returns what execute last wrote, as
    # GameState's accessor does.
    def tracking_game_state(**attrs)
      state = build_game_state(**attrs)
      allow(state).to receive(:danger=) { |value| allow(state).to receive(:danger).and_return(value) }
      state
    end

    # What the tick sent with fput, oldest first.
    def commands_sent
      Array.new(sent_messages.size) { sent_messages.pop }
    end

    describe "'exit' below health_threshold" do
      it "sends 'exit' at 19 health with health_threshold 20" do
        DRStats.health = 19

        registered_safety_process.execute(tracking_game_state)

        expect(commands_sent).to eq(['exit'])
      end

      it "sends no 'exit' at exactly health_threshold 20" do
        DRStats.health = 20

        registered_safety_process.execute(tracking_game_state)

        expect(commands_sent).to be_empty
      end
    end

    describe 'standing up' do
      it 'stands up when the tick finds the character off its feet' do
        $standing = false

        registered_safety_process.execute(tracking_game_state)

        expect(DRC).to have_received(:fix_standing).once
      end

      it 'leaves a standing character alone' do
        $standing = true

        registered_safety_process.execute(tracking_game_state)

        expect(DRC).not_to have_received(:fix_standing)
      end
    end

    # The tick that escapes during the last kill, a clean-up tick (which skips the
    # chain) and a normal tick that stops the hunt all reach the housekeeping.
    {
      'a last-kill tick that escapes for bleeding' => [{ finish_killing?: true }, true],
      'a clean-up tick, which skips the stop'      => [{ cleaning_up?: true }, false],
      'a normal tick that stops for bleeding'      => [{}, true]
    }.each do |tick, (state_attrs, stops)|
      it "still exits, stands up and runs ;tendme for a blood mite on #{tick}" do
        DRStats.health = 19
        $standing = false
        $bleeding = true
        safety = registered_safety_process
        deliver('You notice a blood mite on your neck.')

        safety.execute(tracking_game_state(**state_attrs))

        expect(commands_sent).to eq(['exit'])
        expect(DRC).to have_received(:fix_standing).once
        expect(Script).to have_received(:start_child).with('tendme', '').once
        if stops
          expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: true, reason: :bleeding)
        else
          expect($COMBAT_TRAINER).not_to have_received(:stop)
        end
      end
    end

    describe 'the danger retreat' do
      it 'is not in danger at exactly 75 health: no retreat, and danger recorded as false' do
        DRStats.health = 75
        game_state = tracking_game_state

        registered_safety_process.execute(game_state)

        expect(DRC).not_to have_received(:retreat)
        expect(game_state.danger).to be(false)
      end

      it 'retreats once and records the danger at 74 health' do
        DRStats.health = 74
        game_state = tracking_game_state

        registered_safety_process.execute(game_state)

        expect(DRC).to have_received(:retreat).once
        expect(game_state.danger).to be(true)
      end

      # In danger, in_danger? has already run keep_away. A creature that closes in again
      # while that retreat goes out is left for the next tick, not retreated from a
      # second time on this one.
      it 'retreats once while in danger when the creature closes again during the retreat' do
        DRStats.health = 50
        game_state = tracking_game_state(danger: true, retreating?: true)
        safety = registered_safety_process
        deliver('The jeol moradu closes to melee range on you!')
        allow(DRC).to receive(:retreat) { deliver('The jeol moradu closes to melee range on you!') }

        safety.execute(game_state)

        expect(DRC).to have_received(:retreat).once
        expect(Flags['ct-engaged']).to be_truthy
      end

      it 'does not retreat from a creature that closes in when not retreating, and keeps the flag' do
        game_state = tracking_game_state(retreating?: false)
        safety = registered_safety_process
        deliver('The jeol moradu closes to melee range on you!')

        safety.execute(game_state)

        expect(DRC).not_to have_received(:retreat)
        expect(Flags['ct-engaged']).to be_truthy
      end
    end
  end

  # The active-mitigation flag turns a game prompt into a command on the next safety
  # tick, so it must only fire on the game's own line and only ever send a dodge verb.
  describe 'active mitigation' do
    let(:sentence) { 'You believe you could duck out of the way of the leucro, if you act quickly enough.' }

    include GameLineFeed

    # Deliver the lines, run the mitigation step once, and return what was sent to the game.
    def commands_after(*lines)
      sent = []
      allow(DRC).to receive(:bput) do |command, *_matches|
        sent << command
        'You manage to'
      end
      instance = registered_safety_process
      lines.each { |line| deliver(line) }
      instance.send(:active_mitigation)
      sent
    end

    it 'sends the dodge the game offers' do
      expect(commands_after(sentence)).to eq(['duck leucro'])
    end

    it 'still matches the game line when it arrives behind leading tags' do
      expect(commands_after("<pushBold/>#{sentence}")).to eq(['duck leucro'])
    end

    it 'still matches the game line when it arrives behind the spell status' do
      expect(commands_after("<spell>None</spell>#{sentence}")).to eq(['duck leucro'])
    end

    it 'still matches the game line when it arrives behind the spell status that names the spell' do
      expect(commands_after("<spell exist='spell'>Gauge Flow</spell>#{sentence}")).to eq(['duck leucro'])
    end

    it 'accepts every dodge verb the game uses' do
      %w[dip jump duck lean dive].each do |verb|
        line = "You believe you could #{verb} out of the way of the leucro, if you act quickly enough."
        expect(commands_after(line)).to eq(["#{verb} leucro"])
      end
    end

    it 'resets the flag so the dodge is sent once' do
      instance = registered_safety_process
      sent = []
      allow(DRC).to receive(:bput) { |command, *_matches| sent << command }
      deliver(sentence)
      instance.send(:active_mitigation)
      instance.send(:active_mitigation)
      expect(sent).to eq(['duck leucro'])
      expect(Flags['active-mitigation']).to be_falsey
    end

    {
      'ESP'         => %([General][Mallory] "You believe you could duck out of the way of the leucro, if you act quickly enough."),
      'raw ESP'     => %(<pushStream id="thoughts"/>[General][Mallory] "You believe you could duck out of the way of the leucro, if you act quickly enough."<popStream/>),
      'say'         => %(Mallory says, "You believe you could duck out of the way of the leucro, if you act quickly enough."),
      'raw say'     => %(<preset id='speech'>Mallory says</preset>, "You believe you could duck out of the way of the leucro, if you act quickly enough."),
      'whisper'     => %(Mallory whispers, "You believe you could duck out of the way of the leucro, if you act quickly enough."),
      'raw whisper' => %(<preset id='speech'>Mallory whispers</preset>, "You believe you could duck out of the way of the leucro, if you act quickly enough.")
    }.each do |shape, line|
      it "ignores the sentence inside another player's #{shape}" do
        instance = registered_safety_process
        deliver(line)
        expect(Flags['active-mitigation']).to be_falsey
        allow(DRC).to receive(:bput)
        instance.send(:active_mitigation)
        expect(DRC).not_to have_received(:bput)
      end
    end

    it 'sends nothing for a line offering any other verb' do
      expect(commands_after('You believe you could drop out of the way of the sword, if you act quickly enough.')).to be_empty
      expect(Flags['active-mitigation']).to be_falsey
    end

    it 'sends nothing for a non-dodge verb even if the flag is set some other way, and still resets it' do
      allow(DRC).to receive(:bput)
      instance = registered_safety_process
      Flags['active-mitigation'] = /(?<action>\w+) (?<obstacle>\w+)/.match('drop sword')
      instance.send(:active_mitigation)
      expect(DRC).not_to have_received(:bput)
      expect(Flags['active-mitigation']).to be_falsey
    end
  end

  describe 'safety flags only hear the game' do
    include GameLineFeed

    # The same text as other players' ESP, speech and whispers, plain and as raw XML.
    def player_shapes(text)
      {
        'ESP'         => %([General][Mallory] "#{text}"),
        'raw ESP'     => %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
        'say'         => %(Mallory says, "#{text}"),
        'raw say'     => %(<preset id='speech'>Mallory says</preset>, "#{text}"),
        'whisper'     => %(Mallory whispers, "#{text}"),
        'raw whisper' => %(<preset id='speech'>Mallory whispers</preset>, "#{text}")
      }
    end

    let(:game_state) do
      build_game_state.tap do |gs|
        allow(gs).to receive(:sheath_whirlwind_offhand)
        allow(gs).to receive(:wield_whirlwind_offhand)
      end
    end

    before(:each) do
      allow(DRCI).to receive(:get_item_unsafe).and_return(true)
      allow(DRCI).to receive(:wear_item?).and_return(true)
      allow(DRCH).to receive(:bind_wound)
      allow(Script).to receive(:start_child).and_return(nil)
      allow(DRC).to receive(:retreat)
    end

    # Deliver the lines, then run every step that acts on these flags once.
    def run_steps_after(*lines)
      instance = registered_safety_process
      allow(instance).to receive(:waitrt?)
      lines.each { |line| deliver(line) }
      instance.send(:check_item_recovery, game_state)
      instance.send(:tend_lodged)
      instance.send(:tend_parasite)
      instance.send(:keep_away)
    end

    def expect_no_action
      expect(DRCI).not_to have_received(:get_item_unsafe)
      expect(DRCH).not_to have_received(:bind_wound)
      expect(Script).not_to have_received(:start_child)
      expect(DRC).not_to have_received(:retreat)
    end

    # The engaged lines are from game logs; there are no logged examples of the
    # other three, so those use the wording the matchers expect.
    {
      'ct-germshieldlost (pick up and wear)' => [
        'It jerks the steel shield out of your hands!',
        -> { expect(DRCI).to have_received(:get_item_unsafe).with('shield') }
      ],
      'ct-lodged (bind the wound)'           => [
        'You feel pain from the bolt lodged in your right arm.',
        -> { expect(DRCH).to have_received(:bind_wound).with('right arm') }
      ],
      'ct-parasite (run tendme)'             => [
        'You notice a blood mite on your neck.',
        -> { expect(Script).to have_received(:start_child).with('tendme', '') }
      ],
      'ct-engaged melee (retreat)'           => [
        'The jeol moradu closes to melee range on you!',
        -> { expect(DRC).to have_received(:retreat) }
      ],
      'ct-engaged pole (retreat)'            => [
        "You notice an elder Adan'f blademaster as it stealthily closes to pole weapon range on you.",
        -> { expect(DRC).to have_received(:retreat) }
      ]
    }.each do |name, (game_line, acted)|
      describe name do
        it 'acts on the game line' do
          run_steps_after(game_line)
          instance_exec(&acted)
        end

        it 'acts on the game line behind leading tags' do
          run_steps_after("<pushBold/><pushStream id=\"combat\"/>#{game_line}")
          instance_exec(&acted)
        end

        it 'ignores the line inside every player-text shape' do
          player_shapes(game_line).each_value { |line| run_steps_after(line) }
          expect_no_action
        end
      end
    end

    it 'still retreats when tags sit inside the line, as around a bolded creature name' do
      run_steps_after('<pushBold/>The jeol moradu<popBold/> closes to melee range on you!')
      expect(DRC).to have_received(:retreat)
    end

    # ct-itemdropped is anchored with a bare '^', without the leading-tag allowance the
    # flags above have, so it is not in their table. Neither line is in a log sample;
    # these are the wordings the matchers expect.
    describe 'ct-itemdropped (pick the item back up)' do
      {
        'hand-loss line' => 'Your steel broadsword falls to your feet.',
        'lost-grip line' => 'You cannot maintain your grip on the steel broadsword, and it falls to the ground!'
      }.each do |name, game_line|
        it "picks the item back up after the #{name}" do
          run_steps_after(game_line)

          expect(DRCI).to have_received(:get_item_unsafe).with('steel broadsword')
        end

        it "ignores the #{name} inside every player-text shape" do
          player_shapes(game_line).each_value { |line| run_steps_after(line) }

          expect_no_action
        end
      end
    end
  end

  # Each safety flag stays set until its step resets it, and SafetyProcess runs every
  # tick, so a step that dropped its reset would repeat its bind, ;tendme, retreat or
  # pick-up on every tick until the hunt ended. These use the real matchers and whole
  # ticks: one game line, two ticks, one action. The engaged line is from game logs; the
  # others are the wordings the matchers expect.
  describe 'acting once on each safety flag' do
    include GameLineFeed

    let(:game_state) do
      build_game_state.tap do |gs|
        allow(gs).to receive(:sheath_whirlwind_offhand)
        allow(gs).to receive(:wield_whirlwind_offhand)
      end
    end

    before(:each) do
      DRStats.health = 100
      allow(DRCI).to receive(:get_item_unsafe).and_return(true)
      allow(DRCI).to receive(:wear_item?).and_return(true)
      allow(DRCH).to receive(:bind_wound)
      allow(Script).to receive(:start_child).and_return(nil)
      allow(DRC).to receive(:retreat)
      allow(DRC).to receive(:bput)
      allow(DRC).to receive(:beep)
    end

    # The five-line alarm SafetyProcess raises when an item it lost stays lost.
    def expect_loss_alarm(item)
      expect(DRC).to have_received(:message).with("UNABLE TO RECOVER FROM #{item} LOSS!").exactly(5).times
      expect(DRC).to have_received(:beep).exactly(5).times
    end

    def expect_no_loss_alarm
      expect(DRC).not_to have_received(:message).with(/UNABLE TO RECOVER/)
      expect(DRC).not_to have_received(:beep)
    end

    describe 'ct-lodged' do
      it 'binds the wound once over two ticks and clears the flag' do
        safety = registered_safety_process
        deliver('You feel pain from the bolt lodged in your right arm.')

        2.times { safety.execute(game_state) }

        expect(DRCH).to have_received(:bind_wound).with('right arm').once
        expect(Flags['ct-lodged']).to be_falsey
      end

      it 'binds once when the same line arrives twice before a tick' do
        safety = registered_safety_process
        2.times { deliver('You feel pain from the bolt lodged in your right arm.') }

        2.times { safety.execute(game_state) }

        expect(DRCH).to have_received(:bind_wound).once
      end

      it 'binds again for a second lodged line that arrives after the first was bound' do
        safety = registered_safety_process
        deliver('You feel pain from the bolt lodged in your right arm.')
        safety.execute(game_state)

        deliver('You feel pain from the bolt lodged in your left leg.')
        safety.execute(game_state)

        expect(DRCH).to have_received(:bind_wound).twice
        expect(DRCH).to have_received(:bind_wound).with('left leg')
      end
    end

    describe 'ct-parasite' do
      it 'runs ;tendme once over two ticks and clears the flag' do
        safety = registered_safety_process
        deliver('You notice a blood mite on your neck.')

        2.times { safety.execute(game_state) }

        expect(Script).to have_received(:start_child).with('tendme', '').once
        expect(Flags['ct-parasite']).to be_falsey
      end
    end

    describe 'ct-engaged' do
      it 'retreats once over two ticks while retreating, and clears the flag' do
        retreating_state = build_game_state(retreating?: true)
        safety = registered_safety_process
        deliver('The jeol moradu closes to melee range on you!')

        2.times { safety.execute(retreating_state) }

        expect(DRC).to have_received(:retreat).once
        expect(Flags['ct-engaged']).to be_falsey
      end

      # in_danger? retreats first and then runs keep_away; with the engaged flag left
      # set, keep_away would send a second retreat on the same tick.
      it 'retreats once, not twice, when danger starts on the tick an engaged line came in' do
        DRStats.health = 50
        safety = registered_safety_process
        deliver('The jeol moradu closes to melee range on you!')

        safety.execute(game_state)

        expect(DRC).to have_received(:retreat).once
        expect(Flags['ct-engaged']).to be_falsey
      end
    end

    describe 'active-mitigation' do
      # Flags match case-insensitively, so a capitalised verb still sets the flag.
      it 'sends the dodge verb in lower case once when the line capitalises it' do
        safety = registered_safety_process
        deliver('You believe you could Duck out of the way of the leucro, if you act quickly enough.')

        2.times { safety.execute(game_state) }

        expect(DRC).to have_received(:bput).with('duck leucro', any_args).once
      end
    end

    describe 'ct-germshieldlost' do
      it 'picks the shield up and wears it once over two ticks, and clears the flag' do
        safety = registered_safety_process
        deliver('It jerks the steel shield out of your hands!')

        2.times { safety.execute(game_state) }

        expect(DRCI).to have_received(:get_item_unsafe).once
        expect(DRCI).to have_received(:wear_item?).with('shield').once
        expect_no_loss_alarm
        expect(Flags['ct-germshieldlost']).to be_falsey
      end

      it 'raises the loss alarm when the shield it picked up cannot be worn, and does not retry' do
        allow(DRCI).to receive(:wear_item?).and_return(false)
        safety = registered_safety_process
        deliver('It jerks the steel shield out of your hands!')

        2.times { safety.execute(game_state) }

        expect(DRCI).to have_received(:get_item_unsafe).once
        expect_loss_alarm('shield')
        expect(Flags['ct-germshieldlost']).to be_falsey
      end

      it 'raises the loss alarm without trying to wear a shield it could not pick up' do
        allow(DRCI).to receive(:get_item_unsafe).and_return(false)
        safety = registered_safety_process
        deliver('It jerks the steel shield out of your hands!')

        safety.execute(game_state)

        expect(DRCI).not_to have_received(:wear_item?)
        expect_loss_alarm('shield')
      end
    end

    describe 'ct-itemdropped' do
      it 'picks the item up once over two ticks, without wearing it, and clears the flag' do
        safety = registered_safety_process
        deliver('Your steel broadsword falls to your feet.')

        2.times { safety.execute(game_state) }

        expect(DRCI).to have_received(:get_item_unsafe).once
        expect(DRCI).not_to have_received(:wear_item?)
        expect_no_loss_alarm
        expect(Flags['ct-itemdropped']).to be_falsey
      end

      it 'takes the item named in the lost-grip line' do
        registered_safety_process

        deliver('You cannot maintain your grip on the steel broadsword, and it falls to the ground!')

        expect(Flags['ct-itemdropped'][:item]).to eq('steel broadsword')
      end

      it 'puts the whirlwind offhand away before the pick-up and wields it again after' do
        steps = []
        allow(game_state).to receive(:sheath_whirlwind_offhand) { steps << :sheath_offhand }
        allow(DRCI).to receive(:get_item_unsafe) { steps << :pick_up; true }
        allow(game_state).to receive(:wield_whirlwind_offhand) { steps << :wield_offhand }
        safety = registered_safety_process
        deliver('Your steel broadsword falls to your feet.')

        safety.execute(game_state)

        expect(steps).to eq(%i[sheath_offhand pick_up wield_offhand])
      end

      it 'raises the loss alarm when the pick-up fails, clears the flag and still wields the offhand again' do
        allow(DRCI).to receive(:get_item_unsafe).and_return(false)
        safety = registered_safety_process
        deliver('Your steel broadsword falls to your feet.')

        2.times { safety.execute(game_state) }

        expect(DRCI).to have_received(:get_item_unsafe).once
        expect_loss_alarm('steel broadsword')
        expect(game_state).to have_received(:wield_whirlwind_offhand).once
        expect(Flags['ct-itemdropped']).to be_falsey
      end

      it 'frees the other hand for the pick-up, then takes back what that hand held, with no swap' do
        steps = []
        equipment_manager = double('EquipmentManager')
        allow(equipment_manager).to receive(:stow_weapon) do |item|
          steps << [:stow, item]
          $left_hand = nil
          true
        end
        allow(DRCI).to receive(:get_item_unsafe) do
          steps << :pick_up
          $right_hand = 'steel broadsword'
          true
        end
        allow(equipment_manager).to receive(:wield_weapon?) do |item|
          steps << [:wield, item]
          $left_hand = 'target shield'
          true
        end
        $left_hand = 'target shield'
        safety = registered_safety_process(equipment_manager: equipment_manager)
        allow(safety).to receive(:fput)
        deliver('Your steel broadsword falls to your feet.')

        safety.execute(game_state)

        expect(steps).to eq([[:stow, 'target shield'], :pick_up, [:wield, 'target shield']])
        expect(safety).not_to have_received(:fput).with('swap')
      end

      it 'swaps hands when the two items come back in each other\'s hand' do
        equipment_manager = double('EquipmentManager')
        allow(equipment_manager).to receive(:stow_weapon) { $left_hand = nil; true }
        allow(DRCI).to receive(:get_item_unsafe) { $left_hand = 'steel broadsword'; true }
        allow(equipment_manager).to receive(:wield_weapon?) { $right_hand = 'target shield'; true }
        $left_hand = 'target shield'
        safety = registered_safety_process(equipment_manager: equipment_manager)
        allow(safety).to receive(:fput)
        deliver('Your steel broadsword falls to your feet.')

        safety.execute(game_state)

        expect(safety).to have_received(:fput).with('swap').once
      end
    end
  end

  # The Vanish and stunned exits compare health with '<': exactly at the threshold the
  # hunt goes on, one point under it stops.
  describe 'escape thresholds and the stun wait' do
    context 'with a Thief who knows Vanish and safety_escape_health_threshold 90' do
      before(:each) do
        DRStats.guild = 'Thief'
        DRSpells._set_known_spells({ 'Vanish' => true })
      end

      it 'keeps hunting, without Vanish, at exactly 90 health' do
        run_safety_tick(health: 90, safety_escape_health_threshold: 90)

        expect(DRCA).not_to have_received(:activate_khri?)
        expect($COMBAT_TRAINER).not_to have_received(:stop)
      end

      it 'vanishes and stops at 89 health' do
        run_safety_tick(health: 89, safety_escape_health_threshold: 90)

        expect(DRCA).to have_received(:activate_khri?).with(false, 'Vanish')
        expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: true, reason: :ct_vanish)
      end

      # Khri cannot be activated while stunned, so the Vanish waits for the stun to pass.
      it 'waits out a stun before activating Vanish' do
        safety = build_safety_process(safety_escape_health_threshold: 90)
        stub_post_safety(safety)
        stun_pauses_left = 2
        allow(safety).to receive(:stunned?) { stun_pauses_left.positive? }
        allow(safety).to receive(:pause) { stun_pauses_left -= 1 }
        stunned_at_vanish = nil
        allow(DRCA).to receive(:activate_khri?) do
          stunned_at_vanish = stun_pauses_left.positive?
          true
        end

        safety.execute(build_game_state)

        expect(safety).to have_received(:pause).with(0.1).twice
        expect(stunned_at_vanish).to be(false)
      end
    end

    context 'with safety_exit_when_stunned and no escape threshold (the 80 floor)' do
      it 'keeps hunting when stunned at exactly 80 health' do
        run_safety_tick(safety_exit_when_stunned: true, stop_on_bleeding: false, stunned: true, health: 80)

        expect($COMBAT_TRAINER).not_to have_received(:stop)
      end

      it 'stops when stunned at 79 health' do
        run_safety_tick(safety_exit_when_stunned: true, stop_on_bleeding: false, stunned: true, health: 79)

        expect($COMBAT_TRAINER).to have_received(:stop).with(emergency: true, reason: :ct_stunned)
      end
    end

    context 'when bleeding with no bleed stop and no heal-over-time' do
      it 'leaves ;tendme alone when no wound is tendable' do
        allow(DRCH).to receive(:has_tendable_bleeders?).and_return(false)
        allow(Script).to receive(:start_child).and_return(nil)

        run_safety_tick(stop_on_bleeding: false, bleeding: true)

        expect(DRCH).to have_received(:has_tendable_bleeders?)
        expect(Script).not_to have_received(:start_child)
      end
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_warhorn_egg_spec.rb
# ###################################################################

# ===========================================================================
# AbilityProcess warhorn/egg discovery and usage
# ===========================================================================
RSpec.describe AbilityProcess do
  before(:each) do
    allow(DRC).to receive(:bput).and_return('Roundtime')
    allow(DRC).to receive(:message)
  end

  # ===========================================================================
  # #discover_egg
  # ===========================================================================
  describe '#discover_egg' do
    it 'records the game ID when egg is found' do
      instance = build_ability_process
      hands = stub_hands
      allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '12345', 'egg') }

      instance.send(:discover_egg, 'egg')

      expect(instance.instance_variable_get(:@egg_ids)).to eq(['12345'])
    end

    it 'stows by game ID after discovery' do
      instance = build_ability_process
      hands = stub_hands
      allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '12345', 'egg') }

      instance.send(:discover_egg, 'egg')

      expect(DRCI).to have_received(:stow_item?).with('#12345')
    end

    # Alexzander, 2026-09-29 03:20:01: a traveler's pack (#120784424) filled
    # the right hand, "get my egg" put the egg in the left hand, and the pack's
    # ID was recorded as the egg. Every later "invoke #120784424" answered "You
    # hold the traveler's pack..." and timed out after 15s (291 times that day).
    context 'when the right hand is already holding something' do
      it 'records the egg that landed in the left hand' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '116118694', 'glass egg') }

        instance.send(:discover_egg, 'egg')

        expect(instance.instance_variable_get(:@egg_ids)).to eq(['116118694'])
      end

      it 'stows the egg, not the right-hand item' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '116118694', 'glass egg') }

        instance.send(:discover_egg, 'egg')

        expect(DRCI).to have_received(:stow_item?).with('#116118694')
      end
    end

    context 'when the egg is already in hand ("You are already holding that")' do
      it 'records the held egg' do
        instance = build_ability_process
        stub_hands(right: ['120784424', 'pack'], left: ['116118694', 'egg'])
        allow(DRCI).to receive(:get_item?).with('egg').and_return(true)

        instance.send(:discover_egg, 'egg')

        expect(instance.instance_variable_get(:@egg_ids)).to eq(['116118694'])
      end

      it 'recognizes the second egg by its noun, not by the ordinal' do
        instance = build_ability_process(egg_ids: ['116118694']) # first egg already stowed
        stub_hands(left: ['130000001', 'egg'])
        allow(DRCI).to receive(:get_item?).with('second egg').and_return(true)

        instance.send(:discover_egg, 'second egg')

        expect(instance.instance_variable_get(:@egg_ids)).to eq(%w[116118694 130000001])
      end
    end

    # A character with no STOW container keeps its first egg in hand, and
    # DRCI.get_item? reports success whenever an egg is in hand -- even when
    # "get my second egg" found nothing.
    context 'when the first egg is still in hand and the second get finds nothing' do
      it 'does not record the first egg twice' do
        instance = build_ability_process(egg_ids: ['116118694'])
        stub_hands(right: ['116118694', 'egg'])
        allow(DRCI).to receive(:get_item?).with('second egg').and_return(true)

        instance.send(:discover_egg, 'second egg')

        expect(instance.instance_variable_get(:@egg_ids)).to eq(['116118694'])
      end

      it 'warns that the second egg was not found' do
        instance = build_ability_process(egg_ids: ['116118694'])
        stub_hands(right: ['116118694', 'egg'])
        allow(DRCI).to receive(:get_item?).with('second egg').and_return(true)

        instance.send(:discover_egg, 'second egg')

        expect(DRC).to have_received(:message).with(/Could not find 'second egg'/)
      end
    end

    context 'when the second egg lands beside a first egg still in hand' do
      it 'records the second egg' do
        instance = build_ability_process(egg_ids: ['116118694'])
        hands = stub_hands(right: ['116118694', 'egg'])
        allow(DRCI).to receive(:get_item?).with('second egg') { take_into_hand(hands, '130000001', 'egg') }

        instance.send(:discover_egg, 'second egg')

        expect(instance.instance_variable_get(:@egg_ids)).to eq(%w[116118694 130000001])
      end
    end

    it 'warns and does not record when egg is not found' do
      instance = build_ability_process
      allow(DRCI).to receive(:get_item?).with('second egg').and_return(false)

      instance.send(:discover_egg, 'second egg')

      expect(instance.instance_variable_get(:@egg_ids)).to be_empty
      expect(DRC).to have_received(:message).with(/Could not find 'second egg'/)
    end
  end

  # ===========================================================================
  # #discover_warhorn
  # ===========================================================================
  describe '#discover_warhorn' do
    it 'records worn warhorn when remove succeeds' do
      instance = build_ability_process
      hands = stub_hands
      allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '99', 'warhorn') }

      instance.send(:discover_warhorn, 'warhorn')

      items = instance.instance_variable_get(:@warhorn_items)
      expect(items).to eq([{ id: '99', worn: true }])
    end

    it 're-wears a worn warhorn after discovery' do
      instance = build_ability_process
      hands = stub_hands
      allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '99', 'warhorn') }

      instance.send(:discover_warhorn, 'warhorn')

      expect(DRCI).to have_received(:wear_item?).with('#99')
    end

    it 'records stowed warhorn when remove fails but get succeeds' do
      instance = build_ability_process
      hands = stub_hands
      allow(DRCI).to receive(:remove_item?).with('horn').and_return(false)
      allow(DRCI).to receive(:get_item?).with('horn') { take_into_hand(hands, '50', 'horn') }

      instance.send(:discover_warhorn, 'horn')

      items = instance.instance_variable_get(:@warhorn_items)
      expect(items).to eq([{ id: '50', worn: false }])
    end

    context 'when the right hand is already holding something' do
      it 'records a removed warhorn that landed in the left hand' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '116110152', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '116110152', worn: true }])
      end

      it 're-wears the warhorn, not the right-hand item' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '116110152', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'warhorn')

        expect(DRCI).to have_received(:wear_item?).with('#116110152')
      end

      # In game, 2026-09-29: "You get a mammoth tusk warhorn gilded with gold
      # flames ..." -> GameObj.left_hand.name "mammoth-tusk warhorn".
      it "finds the warhorn by the noun in its hand name" do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '122645043', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '122645043', worn: true }])
      end

      it 'finds the warhorn by a shortened noun, as the game allows' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('warh') { take_into_hand(hands, '122645043', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'warh')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '122645043', worn: true }])
      end

      # The game matches nouns by prefix only: "horn" never names a warhorn.
      it 'does not take a warhorn in the other hand for a configured "horn"' do
        instance = build_ability_process
        hands = stub_hands(right: ['122645043', 'mammoth-tusk warhorn'])
        allow(DRCI).to receive(:remove_item?).with('horn') { take_into_hand(hands, '140000001', "ram's horn") }

        instance.send(:discover_warhorn, 'horn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '140000001', worn: true }])
      end

      # e.g. combat-trainer restarted after dying mid-exhale: "remove my
      # warhorn" -> "Remove what?", "get my warhorn" -> "You are already
      # holding that".
      it 'records a warhorn already in hand as stowed, not worn, when remove fails' do
        instance = build_ability_process
        stub_hands(right: ['120784424', "traveler's pack"], left: ['122645043', 'mammoth-tusk warhorn'])
        allow(DRCI).to receive(:remove_item?).with('warhorn').and_return(false)
        allow(DRCI).to receive(:get_item?).with('warhorn').and_return(true)

        instance.send(:discover_warhorn, 'warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '122645043', worn: false }])
      end

      it 'matches an adjective + noun warhorn name by its noun' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('kertig warhorn') { take_into_hand(hands, '116110152', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'kertig warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '116110152', worn: true }])
      end

      it 'matches the noun regardless of how the name is capitalized' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('Warhorn') { take_into_hand(hands, '116110152', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'Warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '116110152', worn: true }])
      end

      it 'records a fetched warhorn that landed in the left hand' do
        instance = build_ability_process
        hands = stub_hands(right: ['120784424', "traveler's pack"])
        allow(DRCI).to receive(:remove_item?).with('warhorn').and_return(false)
        allow(DRCI).to receive(:get_item?).with('warhorn') { take_into_hand(hands, '116110152', 'mammoth-tusk warhorn') }

        instance.send(:discover_warhorn, 'warhorn')

        expect(instance.instance_variable_get(:@warhorn_items)).to eq([{ id: '116110152', worn: false }])
      end
    end

    it 'warns when warhorn is not found at all' do
      instance = build_ability_process
      allow(DRCI).to receive(:remove_item?).with('horn').and_return(false)
      allow(DRCI).to receive(:get_item?).with('horn').and_return(false)

      instance.send(:discover_warhorn, 'horn')

      expect(instance.instance_variable_get(:@warhorn_items)).to be_empty
      expect(DRC).to have_received(:message).with(/Could not find warhorn 'horn'/)
    end
  end

  # ===========================================================================
  # #set_warhorn_or_egg
  # ===========================================================================
  describe '#set_warhorn_or_egg' do
    it 'builds rotation with both egg and warhorn when both are found' do
      instance = build_ability_process(egg_count: 1, warhorn_nouns: ['warhorn'])
      hands = stub_hands
      allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '10', 'egg') }
      allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '11', 'warhorn') }

      instance.send(:set_warhorn_or_egg)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[egg warhorn])
    end

    it 'builds rotation with only egg when no warhorns configured' do
      instance = build_ability_process(egg_count: 1, warhorn_nouns: [])
      hands = stub_hands
      allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '10', 'egg') }

      instance.send(:set_warhorn_or_egg)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(['egg'])
    end

    it 'warns when no items are found at all' do
      instance = build_ability_process(egg_count: 1, warhorn_nouns: ['warhorn'])
      allow(DRCI).to receive(:get_item?).and_return(false)
      allow(DRCI).to receive(:remove_item?).and_return(false)

      instance.send(:set_warhorn_or_egg)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to be_empty
      expect(DRC).to have_received(:message).with(/No eggs or warhorns found/)
    end

    it 'warns when fewer eggs found than configured' do
      instance = build_ability_process(egg_count: 2, warhorn_nouns: [])
      hands = stub_hands
      allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '10', 'egg') }
      allow(DRCI).to receive(:get_item?).with('second egg').and_return(false)

      instance.send(:set_warhorn_or_egg)

      expect(DRC).to have_received(:message).with(/wanted 2 egg.*only found 1/)
    end
  end

  # ===========================================================================
  # #use_warhorn_or_egg -- room effect gate
  # ===========================================================================
  describe '#use_warhorn_or_egg' do
    it 'skips when room effect is still active (< 600s)' do
      UserVars.warhorn = { "last_warhorn_or_egg" => Time.now - 300 }
      instance = build_ability_process(warhorn_or_egg: ['egg'], egg_ids: ['10'])
      game_state = build_game_state

      instance.send(:use_warhorn_or_egg, game_state)

      expect(DRC).not_to have_received(:bput).with(/invoke/, anything, anything, anything, anything, anything)
    end

    it 'attempts use when room effect has expired (>= 600s)' do
      UserVars.warhorn = { "last_warhorn_or_egg" => Time.now - 601 }
      instance = build_ability_process(
        warhorn_or_egg: ['egg'],
        egg_ids: ['10'],
        item_cooldowns: {}
      )
      game_state = build_game_state
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      instance.send(:use_warhorn_or_egg, game_state)

      expect(DRC).to have_received(:bput).with("invoke #10", anything, anything, anything, anything, anything)
    end

    it 'rotates the type after each call' do
      UserVars.warhorn = { "last_warhorn_or_egg" => Time.now - 601 }
      instance = build_ability_process(
        warhorn_or_egg: %w[egg warhorn],
        egg_ids: ['10'],
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {}
      )
      game_state = build_game_state
      allow(DRC).to receive(:bput).and_return('light envelops the area briefly')

      instance.send(:use_warhorn_or_egg, game_state)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[warhorn egg])
    end
  end

  # ===========================================================================
  # #use_egg? -- per-item cooldown and error handling
  # ===========================================================================
  describe '#use_egg?' do
    it 'returns true on successful invocation' do
      instance = build_ability_process(egg_ids: ['10'], item_cooldowns: {})
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      expect(instance.send(:use_egg?)).to be true
    end

    it 'records cooldown timestamp on success' do
      instance = build_ability_process(egg_ids: ['10'], item_cooldowns: {})
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      instance.send(:use_egg?)

      cooldowns = instance.instance_variable_get(:@item_cooldowns)
      expect(cooldowns['10']).to be_within(2).of(Time.now)
    end

    it 'skips egg on cooldown and tries the next one' do
      instance = build_ability_process(
        egg_ids: %w[10 20],
        item_cooldowns: { '10' => Time.now }
      )
      allow(DRC).to receive(:bput).with("invoke #20", anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      expect(instance.send(:use_egg?)).to be true
      expect(DRC).not_to have_received(:bput).with("invoke #10", anything, anything, anything, anything, anything)
    end

    it 'returns false and removes egg type when area inhibits' do
      rotation = %w[egg warhorn]
      instance = build_ability_process(
        egg_ids: ['10'],
        item_cooldowns: {},
        warhorn_or_egg: rotation
      )
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('Something about the area inhibits')

      result = instance.send(:use_egg?)

      expect(result).to be false
      expect(rotation).not_to include('egg')
    end

    it 'removes a missing egg from the list and tries remaining' do
      instance = build_ability_process(
        egg_ids: %w[10 20],
        item_cooldowns: {},
        warhorn_or_egg: ['egg']
      )
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('Invoke what?')
      allow(DRC).to receive(:bput).with("invoke #20", anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      expect(instance.send(:use_egg?)).to be true
      expect(instance.instance_variable_get(:@egg_ids)).to eq(['20'])
    end

    it 'returns false when all eggs are missing' do
      instance = build_ability_process(
        egg_ids: ['10'],
        item_cooldowns: {},
        warhorn_or_egg: ['egg']
      )
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('Invoke what?')

      expect(instance.send(:use_egg?)).to be false
    end

    it 'sets a 60s retry cooldown when egg is dim/sluggish' do
      instance = build_ability_process(egg_ids: ['10'], item_cooldowns: {})
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('The red light within the egg is dim and moves about sluggishly')

      instance.send(:use_egg?)

      cooldown = instance.instance_variable_get(:@item_cooldowns)['10']
      expect(cooldown).to be_within(2).of(Time.now - 900 + 60)
    end

    it 'returns false when hidden and cannot use egg' do
      instance = build_ability_process(egg_ids: ['10'], item_cooldowns: {})
      allow(DRC).to receive(:bput).with("invoke #10", anything, anything, anything, anything, anything)
                                  .and_return('You cannot stay hidden while using the egg.')

      expect(instance.send(:use_egg?)).to be false
    end

    it 'returns false when egg_ids is empty' do
      instance = build_ability_process(egg_ids: [], item_cooldowns: {})

      expect(instance.send(:use_egg?)).to be false
    end

    it 'returns false when all eggs are on cooldown' do
      instance = build_ability_process(
        egg_ids: %w[10 20],
        item_cooldowns: { '10' => Time.now, '20' => Time.now }
      )

      expect(instance.send(:use_egg?)).to be false
    end
  end

  # ===========================================================================
  # #use_warhorn? -- per-item cooldown and error handling
  # ===========================================================================
  describe '#use_warhorn?' do
    let(:game_state) { build_game_state }

    it 'returns true on successful exhale' do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {}
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get a silver warhorn.')
      allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                  .and_return('You sound a series of bursts from the')
      allow(instance).to receive(:waitrt?)
      allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                  .and_return('You put')

      expect(instance.send(:use_warhorn?, game_state)).to be true
    end

    it 'uses remove verb for worn warhorns' do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: true }],
        item_cooldowns: {}
      )
      allow(DRC).to receive(:bput).with("remove #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You remove a silver warhorn.')
      allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                  .and_return('You sound a series of bursts from the')
      allow(instance).to receive(:waitrt?)
      allow(DRC).to receive(:bput).with("wear #20", anything, anything, anything, anything)
                                  .and_return('You attach')

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(DRC).to have_received(:bput).with("remove #20", anything, anything, anything, anything, anything, anything)
    end

    it 'skips warhorn on cooldown and tries the next one' do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }, { id: '30', worn: false }],
        item_cooldowns: { '20' => Time.now }
      )
      allow(DRC).to receive(:bput).with("get #30", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale #30 lure", anything, anything, anything, anything)
                                  .and_return('You sound a series of bursts from the')
      allow(instance).to receive(:waitrt?)
      allow(DRC).to receive(:bput).with("stow #30", anything, anything, anything, anything)
                                  .and_return('You put')

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(DRC).not_to have_received(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
    end

    it "leaves the horn's own recharge timer alone when lungs are tired" do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {},
        warhorn_cooldown: 1200
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                  .and_return('Your lungs are tired from having sounded a')
      allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                  .and_return('You put')

      instance.send(:use_warhorn?, game_state)

      expect(instance.instance_variable_get(:@item_cooldowns)).not_to have_key('20')
    end

    it 'returns false and removes warhorn type when area inhibits' do
      rotation = %w[warhorn egg]
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {},
        warhorn_or_egg: rotation
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                  .and_return('Something about the area inhibits')
      allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                  .and_return('You put')

      result = instance.send(:use_warhorn?, game_state)

      expect(result).to be false
      expect(rotation).not_to include('warhorn')
    end

    it 'removes a missing warhorn from the list and tries remaining' do
      item1 = { id: '20', worn: false }
      item2 = { id: '30', worn: false }
      instance = build_ability_process(
        warhorn_items: [item1, item2],
        item_cooldowns: {}
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('What were you referring to')
      allow(DRC).to receive(:bput).with("get #30", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale #30 lure", anything, anything, anything, anything)
                                  .and_return('You sound a series of bursts from the')
      allow(instance).to receive(:waitrt?)
      allow(DRC).to receive(:bput).with("stow #30", anything, anything, anything, anything)
                                  .and_return('You put')

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(instance.instance_variable_get(:@warhorn_items)).not_to include(item1)
    end

    it 'returns false when hands are full' do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {}
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You need a free hand')

      expect(instance.send(:use_warhorn?, game_state)).to be false
    end

    it 'returns false when all warhorns are on cooldown' do
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }, { id: '30', worn: false }],
        item_cooldowns: { '20' => Time.now, '30' => Time.now }
      )

      expect(instance.send(:use_warhorn?, game_state)).to be false
    end

    it 'returns false and removes warhorn type when player cannot use warhorns' do
      rotation = %w[warhorn egg]
      instance = build_ability_process(
        warhorn_items: [{ id: '20', worn: false }],
        item_cooldowns: {},
        warhorn_or_egg: rotation
      )
      allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                  .and_return('not accomplishing much and looking rather silly')
      allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                  .and_return('You put')

      result = instance.send(:use_warhorn?, game_state)

      expect(result).to be false
      expect(rotation).not_to include('warhorn')
    end

    it 'wields whirlwind offhand when all warhorns exhausted' do
      instance = build_ability_process(
        warhorn_items: [],
        item_cooldowns: {}
      )

      instance.send(:use_warhorn?, game_state)

      expect(game_state).to have_received(:wield_whirlwind_offhand)
    end
  end

  # ===========================================================================
  # #use_warhorn? -- tired lungs are one cooldown for the whole character
  #
  # "Your lungs are tired from having sounded a warhorn so recently." is about
  # the character, not the horn. Mailicyian carries two stowed horns
  # (#40772505, #40772504); 2026-12-11 00:18:23-27 combat-trainer sent
  # get/exhale/stow for the first, got the tired reply, then did the same for
  # the second and got it again, every 75 s or so: 523 tired replies against
  # 120 sounds from 2026-12-09 to 2026-12-11. No sound ever came less than
  # 1201 s after the previous one, from either horn, and tired replies came up
  # to 1201 s after it, which matches the default warhorn_cooldown of 1200.
  # ===========================================================================
  describe '#use_warhorn? when the lungs are tired' do
    let(:game_state) { build_game_state }
    let(:tired_reply) { 'Your lungs are tired from having sounded a warhorn so recently.' }
    let(:sound_reply) { 'You sound a series of bursts from the warhorn, attempting to lure anything within earshot to your location.' }
    let(:mailicyian_horns) { [{ id: '40772505', worn: false }, { id: '40772504', worn: false }] }

    def stub_horn(id, exhale_reply)
      allow(DRC).to receive(:bput).with("get ##{id}", anything, anything, anything, anything, anything, anything)
                                  .and_return('You get')
      allow(DRC).to receive(:bput).with("exhale ##{id} lure", anything, anything, anything, anything)
                                  .and_return(exhale_reply)
      allow(DRC).to receive(:bput).with("stow ##{id}", anything, anything, anything, anything)
                                  .and_return('You put')
    end

    before(:each) do
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }
    end

    it 'does not try the second horn after the first one gets a tired reply' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', tired_reply)
      stub_horn('40772504', tired_reply)

      expect(instance.send(:use_warhorn?, game_state)).to be false

      expect(DRC).to have_received(:bput).with('exhale #40772505 lure', anything, anything, anything, anything)
      expect(DRC).not_to have_received(:bput).with('get #40772504', anything, anything, anything, anything, anything, anything)
    end

    it 'puts the tired horn away and wields the whirlwind offhand again' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', tired_reply)

      instance.send(:use_warhorn?, game_state)

      expect(DRC).to have_received(:bput).with('stow #40772505', anything, anything, anything, anything)
      expect(game_state).to have_received(:wield_whirlwind_offhand)
    end

    it 'saves when to try again, 60 s on, in UserVars.warhorn' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', tired_reply)

      instance.send(:use_warhorn?, game_state)

      expect(UserVars.warhorn['lungs_tired_until']).to be_within(2).of(Time.now + 60)
    end

    it 'keeps the room-effect timer it already had' do
      last_effect = UserVars.warhorn['last_warhorn_or_egg']
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', tired_reply)

      instance.send(:use_warhorn?, game_state)

      expect(UserVars.warhorn['last_warhorn_or_egg']).to eq(last_effect)
    end

    it 'sends nothing at all while the lungs are still tired' do
      UserVars.warhorn['lungs_tired_until'] = Time.now + 30
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', sound_reply)
      stub_horn('40772504', sound_reply)

      expect(instance.send(:use_warhorn?, game_state)).to be false

      expect(DRC).not_to have_received(:bput)
      expect(game_state).not_to have_received(:sheath_whirlwind_offhand)
    end

    # The saved time outlives the run: a restarted combat-trainer starts with
    # no per-horn timers, and still must not send get/exhale/stow.
    it 'honours a time saved by an earlier run, with no per-horn timers' do
      UserVars.warhorn['lungs_tired_until'] = Time.now + 900
      fresh_run = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})

      fresh_run.send(:use_warhorn?, game_state)

      expect(DRC).not_to have_received(:bput)
    end

    it 'tries the first horn again once the saved time has passed' do
      UserVars.warhorn['lungs_tired_until'] = Time.now - 1
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', sound_reply)

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(DRC).not_to have_received(:bput).with('get #40772504', anything, anything, anything, anything, anything, anything)
    end

    # Mailicyian, 2026-12-11 00:08:09: #40772505 sounded; the next sound
    # from either horn could only come 1201 s or more later.
    it 'after a sound, rests the lungs for warhorn_cooldown seconds for every horn' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', sound_reply)

      expect(instance.send(:use_warhorn?, game_state)).to be true

      expect(UserVars.warhorn['lungs_tired_until']).to be_within(2).of(Time.now + 1200)
    end

    it 'does not take out the other horn when the room effect runs out 601 s after a sound' do
      sounded_at = Time.now
      allow(Time).to receive(:now).and_return(sounded_at)
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', sound_reply)
      stub_horn('40772504', sound_reply)
      instance.send(:use_warhorn?, game_state)

      allow(Time).to receive(:now).and_return(sounded_at + 601)

      expect(instance.send(:use_warhorn?, game_state)).to be false
      expect(DRC).to have_received(:bput).with('get #40772505', anything, anything, anything, anything, anything, anything).once
      expect(DRC).not_to have_received(:bput).with('get #40772504', anything, anything, anything, anything, anything, anything)
    end

    # A bput that sees none of its matches returns '' after its timeout. The
    # exhale may not have happened, so it must not lock every horn for
    # warhorn_cooldown seconds.
    it 'takes out the other horn 601 s after an exhale that got no reply' do
      exhaled_at = Time.now
      allow(Time).to receive(:now).and_return(exhaled_at)
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', '')
      stub_horn('40772504', sound_reply)
      instance.send(:use_warhorn?, game_state)

      allow(Time).to receive(:now).and_return(exhaled_at + 601)

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(DRC).to have_received(:bput).with('get #40772504', anything, anything, anything, anything, anything, anything)
      expect(DRC).to have_received(:bput).with('exhale #40772504 lure', anything, anything, anything, anything)
    end

    it 'saves no lungs rest after an exhale that got no reply' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', '')

      instance.send(:use_warhorn?, game_state)

      expect(UserVars.warhorn['lungs_tired_until']).to be_nil
    end

    it 'still rests the lungs for warhorn_cooldown seconds when the horn sounds' do
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', sound_reply)

      instance.send(:use_warhorn?, game_state)

      expect(UserVars.warhorn['lungs_tired_until']).to be_within(2).of(Time.now + 1200)
    end

    it 'uses a horn again once warhorn_cooldown has passed since the sound' do
      sounded_at = Time.now
      allow(Time).to receive(:now).and_return(sounded_at)
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', sound_reply)
      stub_horn('40772504', sound_reply)
      instance.send(:use_warhorn?, game_state)

      allow(Time).to receive(:now).and_return(sounded_at + 1201)

      expect(instance.send(:use_warhorn?, game_state)).to be true
      expect(DRC).to have_received(:bput).with('exhale #40772505 lure', anything, anything, anything, anything).twice
    end

    it 'tells the user once, not on every 60 s retry' do
      started = Time.now
      allow(Time).to receive(:now).and_return(started)
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {})
      stub_horn('40772505', tired_reply)
      stub_horn('40772504', tired_reply)

      instance.send(:use_warhorn?, game_state)
      allow(Time).to receive(:now).and_return(started + 61)
      instance.send(:use_warhorn?, game_state)
      allow(Time).to receive(:now).and_return(started + 122)
      instance.send(:use_warhorn?, game_state)

      expect(DRC).to have_received(:message).with(/\A\*\*\* combat-trainer: .*lungs are tired/).once
    end

    it 'tells the user again for the next cooldown, after a horn has sounded' do
      started = Time.now
      allow(Time).to receive(:now).and_return(started)
      instance = build_ability_process(warhorn_items: mailicyian_horns, item_cooldowns: {}, warhorn_cooldown: 1200)
      allow(instance).to receive(:waitrt?)
      stub_horn('40772505', tired_reply)
      instance.send(:use_warhorn?, game_state)

      stub_horn('40772505', sound_reply)
      allow(Time).to receive(:now).and_return(started + 61)
      instance.send(:use_warhorn?, game_state)

      stub_horn('40772505', tired_reply)
      allow(Time).to receive(:now).and_return(started + 61 + 1201)
      instance.send(:use_warhorn?, game_state)

      expect(DRC).to have_received(:message).with(/lungs are tired/).twice
    end

    it 'still invokes the egg in the rotation while the lungs are tired' do
      UserVars.warhorn['lungs_tired_until'] = Time.now + 300
      instance = build_ability_process(
        warhorn_or_egg: %w[warhorn egg],
        warhorn_items: mailicyian_horns,
        egg_ids: ['116118694'],
        item_cooldowns: {}
      )
      allow(DRC).to receive(:bput).with('invoke #116118694', anything, anything, anything, anything, anything)
                                  .and_return('light envelops the area briefly')

      instance.send(:use_warhorn_or_egg, game_state)
      UserVars.warhorn['last_warhorn_or_egg'] = Time.now - 601
      instance.send(:use_warhorn_or_egg, game_state)

      expect(DRC).to have_received(:bput).with('invoke #116118694', anything, anything, anything, anything, anything)
      expect(DRC).not_to have_received(:bput).with(/\A(get|exhale) #4077250/, any_args)
    end
  end

  # ===========================================================================
  # #stow_warhorn_item
  # ===========================================================================
  describe '#stow_warhorn_item' do
    it 'uses stow for non-worn items' do
      instance = build_ability_process
      allow(DRC).to receive(:bput).and_return('You put')

      instance.send(:stow_warhorn_item, { id: '20', worn: false })

      expect(DRC).to have_received(:bput).with('stow #20', anything, anything, anything, anything)
    end

    it 'uses wear for worn items' do
      instance = build_ability_process
      allow(DRC).to receive(:bput).and_return('You attach')

      instance.send(:stow_warhorn_item, { id: '20', worn: true })

      expect(DRC).to have_received(:bput).with('wear #20', anything, anything, anything, anything)
    end
  end

  # ===========================================================================
  # Bad YAML config parsing -- tests the case expressions in initialize
  # that produce @warhorn_nouns and @egg_count from raw settings values.
  #
  # We can't call initialize (needs full game I/O), so we replicate the
  # case expressions inline and verify the derived values fed to downstream
  # methods behave correctly.
  # ===========================================================================
  describe 'bad YAML config edge cases' do
    # Replicate the warhorn case expression from initialize
    def warhorn_nouns_from(raw)
      case raw
      when Array then raw
      when String then [raw]
      when true then ['warhorn']
      else []
      end
    end

    # Replicate the egg case expression from initialize
    def egg_count_from(raw)
      case raw
      when Integer then raw
      when true, String then 1
      else 0
      end
    end

    # Replicate the guard that decides whether to call set_warhorn_or_egg
    def should_setup?(nouns, count)
      !(nouns.empty? && count < 1)
    end

    # =========================================================================
    # warhorn config parsing
    # =========================================================================
    describe 'warhorn config parsing' do
      it 'treats integer 42 as no warhorns' do
        nouns = warhorn_nouns_from(42)
        expect(nouns).to eq([])
      end

      it 'treats false as no warhorns' do
        nouns = warhorn_nouns_from(false)
        expect(nouns).to eq([])
      end

      it 'treats nil as no warhorns' do
        nouns = warhorn_nouns_from(nil)
        expect(nouns).to eq([])
      end

      it 'wraps a single string in an array' do
        nouns = warhorn_nouns_from('silver warhorn')
        expect(nouns).to eq(['silver warhorn'])
      end

      it 'passes an array through unchanged' do
        nouns = warhorn_nouns_from(%w[warhorn horn])
        expect(nouns).to eq(%w[warhorn horn])
      end

      it 'treats true as default warhorn noun' do
        nouns = warhorn_nouns_from(true)
        expect(nouns).to eq(['warhorn'])
      end

      it 'passes an empty array through (no warhorns)' do
        nouns = warhorn_nouns_from([])
        expect(nouns).to eq([])
      end

      it 'passes an array with non-string elements through without filtering' do
        nouns = warhorn_nouns_from([true, 42, 'warhorn'])
        expect(nouns).to eq([true, 42, 'warhorn'])
      end
    end

    # =========================================================================
    # egg config parsing
    # =========================================================================
    describe 'egg config parsing' do
      it 'treats integer 0 as zero eggs' do
        expect(egg_count_from(0)).to eq(0)
      end

      it 'treats negative integer as negative count' do
        expect(egg_count_from(-1)).to eq(-1)
      end

      it 'treats integer 2 as two eggs' do
        expect(egg_count_from(2)).to eq(2)
      end

      it 'treats integer 3 as three (even though only 2 ordinals supported)' do
        expect(egg_count_from(3)).to eq(3)
      end

      it 'treats true as 1 egg' do
        expect(egg_count_from(true)).to eq(1)
      end

      it 'treats a string as 1 egg' do
        expect(egg_count_from('yes')).to eq(1)
      end

      it 'treats false as 0 eggs' do
        expect(egg_count_from(false)).to eq(0)
      end

      it 'treats nil as 0 eggs' do
        expect(egg_count_from(nil)).to eq(0)
      end

      it 'treats an array as 0 eggs' do
        expect(egg_count_from([1, 2])).to eq(0)
      end

      it 'treats a hash as 0 eggs' do
        expect(egg_count_from({ count: 2 })).to eq(0)
      end

      it 'treats float 1.5 as 0 eggs (not Integer)' do
        expect(egg_count_from(1.5)).to eq(0)
      end
    end

    # =========================================================================
    # setup guard -- should set_warhorn_or_egg be called?
    # =========================================================================
    describe 'setup guard' do
      it 'skips setup when both empty/zero' do
        expect(should_setup?([], 0)).to be false
      end

      it 'runs setup when warhorn nouns present but egg_count is 0' do
        expect(should_setup?(['warhorn'], 0)).to be true
      end

      it 'runs setup when egg_count is 1 but no warhorn nouns' do
        expect(should_setup?([], 1)).to be true
      end

      it 'runs setup when both present' do
        expect(should_setup?(['warhorn'], 2)).to be true
      end

      it 'runs setup when egg_count is negative (will discover 0 eggs)' do
        expect(should_setup?([], -1)).to be false
      end
    end

    # =========================================================================
    # set_warhorn_or_egg with bad config-derived values
    # =========================================================================
    describe 'set_warhorn_or_egg with degenerate configs' do
      it 'handles egg_count 0 with warhorn_nouns present (warhorn only)' do
        instance = build_ability_process(egg_count: 0, warhorn_nouns: ['warhorn'])
        hands = stub_hands
        allow(DRCI).to receive(:remove_item?).with('warhorn') { take_into_hand(hands, '10', 'warhorn') }

        instance.send(:set_warhorn_or_egg)

        expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(['warhorn'])
        expect(instance.instance_variable_get(:@egg_ids)).to be_empty
      end

      it 'handles warhorn_nouns with non-string elements gracefully' do
        instance = build_ability_process(egg_count: 0, warhorn_nouns: [true, 42])
        allow(DRCI).to receive(:remove_item?).and_return(false)
        allow(DRCI).to receive(:get_item?).and_return(false)

        instance.send(:set_warhorn_or_egg)

        expect(instance.instance_variable_get(:@warhorn_or_egg)).to be_empty
        expect(DRC).to have_received(:message).with(/No eggs or warhorns found/)
      end

      it 'handles egg_count 3 (only discovers first 2, skips unsupported ordinal)' do
        instance = build_ability_process(egg_count: 3, warhorn_nouns: [])
        hands = stub_hands
        call_count = 0
        allow(DRCI).to receive(:get_item?) do |_ordinal|
          call_count += 1
          take_into_hand(hands, "e#{call_count}", 'egg')
        end

        instance.send(:set_warhorn_or_egg)

        # Only 2 ordinals are supported ("egg" and "second egg")
        expect(instance.instance_variable_get(:@egg_ids).size).to eq(2)
        expect(DRC).to have_received(:message).with(/wanted 3 egg.*only found 2/)
      end

      it 'handles empty warhorn_nouns array (no discovery attempted)' do
        instance = build_ability_process(egg_count: 1, warhorn_nouns: [])
        hands = stub_hands
        allow(DRCI).to receive(:get_item?).with('egg') { take_into_hand(hands, '10', 'egg') }

        instance.send(:set_warhorn_or_egg)

        expect(instance.instance_variable_get(:@warhorn_items)).to be_empty
        expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(['egg'])
      end
    end

    # =========================================================================
    # use methods with zero/negative warhorn_cooldown
    # =========================================================================
    describe 'warhorn_cooldown edge cases' do
      let(:game_state) { build_game_state }

      it 'warhorn_cooldown 0 means cooldown expires immediately' do
        instance = build_ability_process(
          warhorn_items: [{ id: '20', worn: false }],
          item_cooldowns: { '20' => Time.now - 1 },
          warhorn_cooldown: 0
        )
        allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                    .and_return('You get')
        allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                    .and_return('You sound a series of bursts from the')
        allow(instance).to receive(:waitrt?)
        allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                    .and_return('You put')

        expect(instance.send(:use_warhorn?, game_state)).to be true
      end

      it 'negative warhorn_cooldown means cooldown is always expired' do
        instance = build_ability_process(
          warhorn_items: [{ id: '20', worn: false }],
          item_cooldowns: { '20' => Time.now },
          warhorn_cooldown: -500
        )
        allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                    .and_return('You get')
        allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                    .and_return('You sound a series of bursts from the')
        allow(instance).to receive(:waitrt?)
        allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                    .and_return('You put')

        expect(instance.send(:use_warhorn?, game_state)).to be true
      end

      it 'lungs-tired retry with cooldown 0 still waits ~60s' do
        instance = build_ability_process(
          warhorn_items: [{ id: '20', worn: false }],
          item_cooldowns: {},
          warhorn_cooldown: 0
        )
        allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                    .and_return('You get')
        allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                    .and_return('Your lungs are tired from having sounded a')
        allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                    .and_return('You put')

        instance.send(:use_warhorn?, game_state)

        expect(UserVars.warhorn['lungs_tired_until']).to be_within(2).of(Time.now + 60)
      end

      it 'warhorn_cooldown 0 leaves the lungs rested right after a sound' do
        instance = build_ability_process(
          warhorn_items: [{ id: '20', worn: false }],
          item_cooldowns: {},
          warhorn_cooldown: 0
        )
        allow(DRC).to receive(:bput).with("get #20", anything, anything, anything, anything, anything, anything)
                                    .and_return('You get')
        allow(DRC).to receive(:bput).with("exhale #20 lure", anything, anything, anything, anything)
                                    .and_return('You sound a series of bursts from the')
        allow(instance).to receive(:waitrt?)
        allow(DRC).to receive(:bput).with("stow #20", anything, anything, anything, anything)
                                    .and_return('You put')

        instance.send(:use_warhorn?, game_state)

        expect(instance.send(:lungs_tired?)).to be false
      end
    end

    # =========================================================================
    # Concurrent removal of all items during use
    # =========================================================================
    describe 'all items vanish during use' do
      let(:game_state) { build_game_state }

      it 'handles all eggs disappearing one by one' do
        instance = build_ability_process(
          egg_ids: %w[10 20 30],
          item_cooldowns: {},
          warhorn_or_egg: ['egg']
        )
        allow(DRC).to receive(:bput).with(/invoke #/, anything, anything, anything, anything, anything)
                                    .and_return('Invoke what?')

        expect(instance.send(:use_egg?)).to be false
        expect(instance.instance_variable_get(:@egg_ids)).to be_empty
      end

      it 'handles all warhorns disappearing one by one' do
        instance = build_ability_process(
          warhorn_items: [
            { id: '20', worn: false },
            { id: '30', worn: false },
            { id: '40', worn: false }
          ],
          item_cooldowns: {}
        )
        allow(DRC).to receive(:bput).with(/get #/, anything, anything, anything, anything, anything, anything)
                                    .and_return('What were you referring to')

        expect(instance.send(:use_warhorn?, game_state)).to be false
        expect(instance.instance_variable_get(:@warhorn_items)).to be_empty
      end
    end

    # =========================================================================
    # Mixed success/failure across multiple items
    # =========================================================================
    describe 'mixed item states' do
      it 'first egg cooldown, second egg missing, third egg succeeds' do
        instance = build_ability_process(
          egg_ids: %w[10 20 30],
          item_cooldowns: { '10' => Time.now },
          warhorn_or_egg: ['egg']
        )
        allow(DRC).to receive(:bput).with("invoke #20", anything, anything, anything, anything, anything)
                                    .and_return('Invoke what?')
        allow(DRC).to receive(:bput).with("invoke #30", anything, anything, anything, anything, anything)
                                    .and_return('light envelops the area briefly')

        expect(instance.send(:use_egg?)).to be true
        expect(instance.instance_variable_get(:@egg_ids)).to eq(%w[10 30])
      end

      it 'first warhorn cooldown, second warhorn lungs-tired, all exhausted' do
        instance = build_ability_process(
          warhorn_items: [
            { id: '20', worn: false },
            { id: '30', worn: false }
          ],
          item_cooldowns: { '20' => Time.now },
          warhorn_cooldown: 1200
        )
        allow(DRC).to receive(:bput).with("get #30", anything, anything, anything, anything, anything, anything)
                                    .and_return('You get')
        allow(DRC).to receive(:bput).with("exhale #30 lure", anything, anything, anything, anything)
                                    .and_return('Your lungs are tired from having sounded a')
        allow(DRC).to receive(:bput).with("stow #30", anything, anything, anything, anything)
                                    .and_return('You put')

        game_state = build_game_state
        expect(instance.send(:use_warhorn?, game_state)).to be false
        expect(UserVars.warhorn['lungs_tired_until']).to be_within(2).of(Time.now + 60)
      end
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_slivers_spec.rb
# ###################################################################

# ===========================================================================
# SpellProcess#check_slivers -- sliver detection and creation for Moon Mages
# ===========================================================================
RSpec.describe SpellProcess do
  # Build a SpellProcess without calling initialize
  def build_spell_process(**overrides)
    instance = SpellProcess.allocate
    defaults = {
      tk_spell: { 'abbrev' => 'tkt', 'slivers' => true },
      tk_ammo: nil,
      settings: OpenStruct.new,
      # Sliver-recreation throttle. Default the timer well into the past so the
      # cooldown is elapsed for tests that are not specifically about throttling.
      sliver_recast_delay: 180,
      sliver_timer: Time.now - 1000
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def build_game_state(**attrs)
    defaults = { casting: false }
    instance_double(GameState, defaults.merge(attrs))
  end

  def setup_moon_mage_with_moonblade
    DRStats.guild = 'Moon Mage'
    DRSpells._set_known_spells({ 'Moonblade' => true })
    UserVars._set_moons({ 'visible' => ['Katamba'] })
    # Stub get_data to return spell data with Moonblade
    $test_data = OpenStruct.new(
      spells: OpenStruct.new(
        spell_data: { 'Moonblade' => { 'mana' => 5, 'prep_time' => 5 } }
      )
    )
  end

  describe '#check_slivers' do
    context 'guard clauses' do
      it 'returns early if character does not know Moonblade' do
        DRStats.guild = 'Moon Mage'
        DRSpells._set_known_spells({})

        instance = build_spell_process
        game_state = build_game_state

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end

      it 'returns early if character is not a Moon Mage' do
        DRStats.guild = 'Warrior Mage'
        DRSpells._set_known_spells({ 'Moonblade' => true })

        instance = build_spell_process
        game_state = build_game_state

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end

      it 'returns early if no TK spell is configured' do
        DRStats.guild = 'Moon Mage'
        DRSpells._set_known_spells({ 'Moonblade' => true })

        instance = build_spell_process(tk_spell: nil)
        game_state = build_game_state

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end

      it 'returns early if already casting' do
        DRStats.guild = 'Moon Mage'
        DRSpells._set_known_spells({ 'Moonblade' => true })

        instance = build_spell_process
        game_state = build_game_state(casting: true)

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end

      it 'returns early if slivers already exist' do
        DRStats.guild = 'Moon Mage'
        DRSpells._set_known_spells({ 'Moonblade' => true })
        DRSpells._set_slivers(true)

        instance = build_spell_process
        game_state = build_game_state

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end

      it 'returns early if no moons are visible' do
        DRStats.guild = 'Moon Mage'
        DRSpells._set_known_spells({ 'Moonblade' => true })
        UserVars._set_moons({ 'visible' => [] })

        instance = build_spell_process
        game_state = build_game_state

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, game_state)
      end
    end

    context 'when slivers need to be created' do
      before(:each) do
        setup_moon_mage_with_moonblade
        # A successful cast is a precondition for breaking a fresh moonblade;
        # the failed-cast behavior is covered in its own context below.
        allow(DRCA).to receive(:cast_spell).and_return(true)
      end

      it 'casts moonblade and breaks it on success' do
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('The slivers drift about')

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).once
        expect(DRC).to have_received(:bput).with('break moonblade', anything, anything, anything).once
      end

      it 'retries up to 3 times on failure' do
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('dissipate without any benefit', 'dissipate without any benefit', 'dissipate without any benefit')

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).exactly(3).times
        expect(DRC).to have_received(:bput).with('break moonblade', anything, anything, anything).exactly(3).times
      end

      it 'stops retrying after first success' do
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('dissipate without any benefit', 'The slivers drift about')

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).exactly(2).times
      end

      it 'logs failure message when all retries are exhausted' do
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('dissipate without any benefit')

        instance = build_spell_process
        game_state = build_game_state

        expect(DRC).to receive(:message).with(/Failed to create slivers.*3 attempts/)
        instance.send(:check_slivers, game_state)
      end

      it 'does not log failure message on success' do
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('The slivers drift about')

        instance = build_spell_process
        game_state = build_game_state

        expect(DRC).not_to receive(:message).with(/Failed to create slivers/)
        instance.send(:check_slivers, game_state)
      end
    end

    # Issue 2 regression: `break moonblade` must be gated on the Moonblade cast
    # actually succeeding. A failed snap-cast (the character lacks the skill to
    # complete the pattern at minimum prep) creates no fresh blade, so an
    # unconditional break would shatter the moonblade already in hand -- the
    # wielded weapon of a moonblade melee trainer -- leaving them unarmed.
    context 'when the moonblade cast fails' do
      before(:each) do
        setup_moon_mage_with_moonblade
        allow(DRC).to receive(:message)
        # Make DRC.bput a spy so `have_received(:bput)` negative assertions work;
        # examples that need a specific break result re-stub the matching args.
        allow(DRC).to receive(:bput)
      end

      it 'never breaks a moonblade when the cast fails (would destroy the wielded weapon)' do
        allow(DRCA).to receive(:cast_spell).and_return(false)

        instance = build_spell_process
        game_state = build_game_state

        expect(DRC).not_to receive(:bput).with('break moonblade', anything, anything, anything)
        instance.send(:check_slivers, game_state)
      end

      it 'retries the cast up to 3 times but never breaks' do
        allow(DRCA).to receive(:cast_spell).and_return(false)

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).exactly(3).times
        expect(DRC).not_to have_received(:bput).with('break moonblade', anything, anything, anything)
      end

      it 'logs the failure message when every cast fails' do
        allow(DRCA).to receive(:cast_spell).and_return(false)

        instance = build_spell_process
        game_state = build_game_state

        expect(DRC).to receive(:message).with(/Failed to create slivers.*3 attempts/)
        instance.send(:check_slivers, game_state)
      end

      it 'breaks only after a cast finally succeeds (fail, fail, then succeed)' do
        allow(DRCA).to receive(:cast_spell).and_return(false, false, true)
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('The slivers drift about')

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).exactly(3).times
        expect(DRC).to have_received(:bput).with('break moonblade', anything, anything, anything).once
      end

      it 'breaks only on the successful cast, not on a later failed one' do
        # cast succeeds first -> break attempted but yields no slivers -> retry;
        # the next two casts FAIL -> must NOT break again on those.
        allow(DRCA).to receive(:cast_spell).and_return(true, false, false)
        allow(DRC).to receive(:bput)
          .with('break moonblade', 'The slivers drift about', 'dissipate without any benefit', 'Break what?')
          .and_return('dissipate without any benefit')

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell).exactly(3).times
        expect(DRC).to have_received(:bput).with('break moonblade', anything, anything, anything).once
      end
    end

    context 'prep time based on Lunar Magic rank' do
      before(:each) do
        setup_moon_mage_with_moonblade
        allow(DRC).to receive(:bput)
          .with('break moonblade', anything, anything, anything)
          .and_return('The slivers drift about')
      end

      it 'uses prep_time 2 for Lunar Magic >= 400' do
        DRSkill._set_rank('Lunar Magic', 450)
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell) do |spell_data, _settings|
          expect(spell_data['prep_time']).to eq(2)
        end
      end

      it 'uses prep_time 3 for Lunar Magic 300-399' do
        DRSkill._set_rank('Lunar Magic', 350)
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell) do |spell_data, _settings|
          expect(spell_data['prep_time']).to eq(3)
        end
      end

      it 'uses prep_time 4 for Lunar Magic 200-299' do
        DRSkill._set_rank('Lunar Magic', 250)
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell) do |spell_data, _settings|
          expect(spell_data['prep_time']).to eq(4)
        end
      end

      it 'does not override prep_time for Lunar Magic < 200' do
        DRSkill._set_rank('Lunar Magic', 150)
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process
        game_state = build_game_state

        instance.send(:check_slivers, game_state)

        expect(DRCA).to have_received(:cast_spell) do |spell_data, _settings|
          # prep_time should remain at the spell data default (5)
          expect(spell_data['prep_time']).to eq(5)
        end
      end
    end

    # sliver_recast_delay throttle: at most one sliver re-creation attempt per
    # delay window (default 180s, user-configurable; 0 disables). Prevents
    # spamming Moonblade casts on targets that consume slivers quickly.
    context 'sliver recast throttle' do
      before(:each) do
        setup_moon_mage_with_moonblade
        allow(DRC).to receive(:bput)
          .with('break moonblade', anything, anything, anything)
          .and_return('The slivers drift about')
      end

      it 'does not cast again while still within the cooldown window' do
        instance = build_spell_process(sliver_recast_delay: 180, sliver_timer: Time.now - 30)

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, build_game_state)
      end

      it 'casts once the cooldown window has elapsed' do
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process(sliver_recast_delay: 180, sliver_timer: Time.now - 181)
        instance.send(:check_slivers, build_game_state)

        expect(DRCA).to have_received(:cast_spell)
      end

      it 'boundary: still throttled one second before the delay elapses' do
        instance = build_spell_process(sliver_recast_delay: 100, sliver_timer: Time.now - 99)

        expect(DRCA).not_to receive(:cast_spell)
        instance.send(:check_slivers, build_game_state)
      end

      it 'respects a custom (shorter) delay that a default 180 would still block' do
        allow(DRCA).to receive(:cast_spell).and_return(true)

        # 30s since last attempt: blocked at the 180 default, allowed at 20s.
        instance = build_spell_process(sliver_recast_delay: 20, sliver_timer: Time.now - 30)
        instance.send(:check_slivers, build_game_state)

        expect(DRCA).to have_received(:cast_spell)
      end

      it 'a delay of 0 disables the throttle entirely' do
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process(sliver_recast_delay: 0, sliver_timer: Time.now)
        instance.send(:check_slivers, build_game_state)

        expect(DRCA).to have_received(:cast_spell)
      end

      it 'starts the cooldown on an attempt so an immediate second call is throttled' do
        allow(DRCA).to receive(:cast_spell).and_return(true)

        instance = build_spell_process(sliver_recast_delay: 180, sliver_timer: Time.now - 1000)
        game_state = build_game_state

        instance.send(:check_slivers, game_state) # attempt: sets the timer
        instance.send(:check_slivers, game_state) # immediately after: throttled

        expect(DRCA).to have_received(:cast_spell).once
      end

      it 'starts the cooldown even when every cast fails (no per-tick retry spam)' do
        allow(DRC).to receive(:message)
        allow(DRCA).to receive(:cast_spell).and_return(false)

        instance = build_spell_process(sliver_recast_delay: 180, sliver_timer: Time.now - 1000)
        game_state = build_game_state

        instance.send(:check_slivers, game_state) # 3 failed casts, sets the timer
        instance.send(:check_slivers, game_state) # throttled: no new casts

        expect(DRCA).to have_received(:cast_spell).exactly(3).times
      end

      it 'does not start the cooldown when no moons are visible (retries next tick)' do
        UserVars._set_moons({ 'visible' => [] })

        instance = build_spell_process(sliver_recast_delay: 180, sliver_timer: Time.now - 1000)
        instance.send(:check_slivers, build_game_state)

        # timer stays in the past so a later tick (with moons up) can still attempt
        expect(instance.instance_variable_get(:@sliver_timer)).to be <= (Time.now - 1000)
      end
    end
  end

  # cast_ritual now routes weapon disposition through the summoned-aware
  # GameState helpers (stow_or_store_weapon / restore_weapon) instead of its
  # own inline break/stow + re-summon/wield branching.
  describe '#cast_ritual' do
    it 'stores the weapon before the ritual and restores it after' do
      allow(DRCMM).to receive(:update_astral_data).and_return(nil)
      instance = build_spell_process
      gs = instance_double(GameState)
      allow(gs).to receive(:reset_stance=)
      expect(gs).to receive(:stow_or_store_weapon).ordered
      expect(gs).to receive(:restore_weapon).ordered
      instance.send(:cast_ritual, { 'ritual' => true }, gs)
    end

    it 'performs the ritual (invoke + DRCA.ritual) when astral data is present' do
      data = { 'ritual' => true, 'abbrev' => 'foo' }
      allow(DRCMM).to receive(:update_astral_data).and_return(data)
      allow(DRCA).to receive(:ritual)
      instance = build_spell_process
      allow(instance).to receive(:check_invoke)
      gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
      allow(gs).to receive(:reset_stance=)

      instance.send(:cast_ritual, data, gs)

      expect(gs).to have_received(:stow_or_store_weapon)
      expect(instance).to have_received(:check_invoke)
      expect(DRCA).to have_received(:ritual).with(data, anything)
      expect(gs).to have_received(:restore_weapon)
    end

    it 'discerns and casts the ritual at the discerned mana when use_auto_mana is set' do
      data = { 'ritual' => true, 'abbrev' => 'eota', 'mana' => 650, 'use_auto_mana' => true }
      allow(DRCMM).to receive(:update_astral_data).and_return(data)
      allow(DRCA).to receive(:check_discern) { |d, _s, _sorcery| d.merge('mana' => 255, 'cambrinth' => nil) }
      allow(DRCA).to receive(:ritual)
      instance = build_spell_process
      allow(instance).to receive(:check_invoke)
      gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
      allow(gs).to receive(:reset_stance=)

      instance.send(:cast_ritual, data, gs)

      expect(DRCA).to have_received(:check_discern).with(data, anything, false)
      expect(DRCA).to have_received(:ritual).with(hash_including('mana' => 255), anything)
    end

    it 'keeps the configured mana when use_auto_mana is not set' do
      data = { 'ritual' => true, 'abbrev' => 'eota', 'mana' => 650 }
      allow(DRCMM).to receive(:update_astral_data).and_return(data)
      allow(DRCA).to receive(:check_discern)
      allow(DRCA).to receive(:ritual)
      instance = build_spell_process
      allow(instance).to receive(:check_invoke)
      gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
      allow(gs).to receive(:reset_stance=)

      instance.send(:cast_ritual, data, gs)

      expect(DRCA).not_to have_received(:check_discern)
      expect(DRCA).to have_received(:ritual).with(hash_including('mana' => 650), anything)
    end

    it 'skips the ritual body but still restores the weapon when astral data is nil' do
      allow(DRCMM).to receive(:update_astral_data).and_return(nil)
      allow(DRCA).to receive(:ritual)
      instance = build_spell_process
      allow(instance).to receive(:check_invoke)
      gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
      allow(gs).to receive(:reset_stance=)

      instance.send(:cast_ritual, { 'ritual' => true }, gs)

      expect(instance).not_to have_received(:check_invoke)
      expect(DRCA).not_to have_received(:ritual)
      expect(gs).to have_received(:restore_weapon)
    end

    it 'resets stance after the ritual' do
      allow(DRCMM).to receive(:update_astral_data).and_return(nil)
      instance = build_spell_process
      gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
      expect(gs).to receive(:reset_stance=).with(true)
      instance.send(:cast_ritual, { 'ritual' => true }, gs)
    end
  end

  # ===========================================================================
  # Failed spell prep must not leave the character wedged (issue #7563).
  #
  # DRCA.prepare? returns false when preparation fails (unknown spell, area
  # interference, exhausted retries, ...). The original bug discarded that value
  # and set game_state.casting = true unconditionally, so #execute bailed on
  # `if game_state.casting` and starved all offensive/training casting until
  # check_timer cleared it 70s later. These specs also cover the follow-up work:
  # disabling genuinely-unknown spells (by abbrev, centrally in prepare_spell so
  # every caller is covered) and fully resetting casting state on the abort path.
  # ===========================================================================
  describe '#prepare_spell' do
    def build_prep_state(**attrs)
      gs = GameState.allocate
      { casting: false, cast_timer: nil }.merge(attrs).each { |k, v| gs.send(:"#{k}=", v) }
      gs
    end

    it 'sets casting when preparation succeeds' do
      allow(DRCA).to receive(:prepare?).and_return('You feel fully prepared to cast your spell.')

      instance = build_spell_process
      gs = build_prep_state
      data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'cambrinth' => [] }

      instance.send(:prepare_spell, data, gs)

      expect(gs.casting).to be true
    end

    it 'leaves casting unset AND does not disable the spell on a transient failure' do
      # prepare? returns false but the unknown-spell flag never trips (e.g. area
      # interference). We must recover WITHOUT permanently disabling a castable
      # spell -- disabling is reserved for the specific "no idea how to cast" line.
      allow(DRCA).to receive(:prepare?).and_return(false)

      instance = build_spell_process
      gs = build_prep_state
      data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3 }

      instance.send(:prepare_spell, data, gs)

      expect(gs.casting).to be false
      expect(gs.cast_timer).to be_nil
      expect(instance.send(:spell_disabled?, 'fire')).to be false
    end

    it 'disables an unknown spell, announces it once, and does not set casting' do
      # Mimic the game replying "You have no idea how to cast that spell".
      allow(DRCA).to receive(:prepare?) do
        Flags['ct-spell-unknown'] = true
        false
      end
      allow(DRC).to receive(:message)

      instance = build_spell_process
      gs = build_prep_state
      data = { 'abbrev' => 'EASE', 'name' => 'Ease Burden', 'mana' => 3 }

      instance.send(:prepare_spell, data, gs)

      expect(instance.send(:spell_disabled?, 'ease')).to be true
      expect(gs.casting).to be false
      expect(DRC).to have_received(:message).once
    end

    it 'short-circuits a disabled spell before pinging the game or firing prep side-effects' do
      # Central guard: a disabled spell must not re-send `prep` (DRCA.prepare?) or
      # run destructive prep side-effects (release_cyclics) -- even a cyclic one.
      instance = build_spell_process(disabled_spells: Set.new(['leth']))
      gs = build_prep_state
      data = { 'abbrev' => 'LETH', 'name' => 'Lethargy', 'mana' => 3, 'cyclic' => true }

      expect(DRCA).not_to receive(:prepare?)
      expect(DRCA).not_to receive(:release_cyclics)

      instance.send(:prepare_spell, data, gs)

      expect(gs.casting).to be false
    end

    it 'clears casting_* sub-flags on the abort path so they do not bleed into the next cast' do
      # A cyclic prep sets casting_cyclic and releases cyclics BEFORE prepare?; a
      # sorcery caller sets casting_sorcery. On failure all must be reset, or the
      # next (non-cyclic/non-sorcery) cast mis-fires avtalia_cyclic / stows a weapon.
      allow(DRCA).to receive(:prepare?).and_return(false)
      allow(DRCA).to receive(:release_cyclics)

      instance = build_spell_process
      instance.instance_variable_set(:@should_invoke, [5]) # stale cambrinth intent from a prior cast
      gs = build_prep_state(casting_sorcery: true)
      data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'cyclic' => true }

      instance.send(:prepare_spell, data, gs)

      expect(DRCA).to have_received(:release_cyclics) # side-effect ran (spell not disabled)
      expect(gs.casting_cyclic).to be false           # ...but the flag it set was reset
      expect(gs.casting_sorcery).to be false
      expect(gs.casting).to be false
      expect(instance.instance_variable_get(:@should_invoke)).to be_nil # no stale cambrinth intent
    end

    # The game warns an empath during the prep when completing the pattern may
    # bring shock. An empath who can still be shocked drops the spell and its
    # mana, so the prep must end there like a failed one: marking the character
    # as casting would make the next ticks charge cambrinth for, wait on, or cast
    # a spell that is no longer prepared.
    context 'when the game warns that completing the spell may bring shock' do
      include GameLineFeed

      def empath_state(permashocked:, **attrs)
        gs = build_prep_state(**attrs)
        gs.instance_variable_set(:@is_empath, true)
        gs.instance_variable_set(:@is_permashocked, permashocked)
        gs
      end

      before do
        # A real SpellProcess, so the shock-warning matcher is the one initialize registers.
        SpellProcess.new(OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} }), double('EquipmentManager'))
        allow(DRC).to receive(:message)
        allow(DRC).to receive(:bput).with('release spell', any_args).and_return('You let your concentration lapse')
        allow(DRC).to receive(:bput).with('release mana', any_args).and_return('You release all')
        allow(DRCA).to receive(:check_to_harness).and_return(false)
        allow(DRCA).to receive(:prepare?) do
          deliver('You are distinctly aware that completion of this spell pattern may bring you shock.')
          'You trace a careful sigil'
        end
      end

      it 'drops the spell, says why, and ends the prep without marking the character as casting' do
        instance = build_spell_process
        gs = empath_state(permashocked: false, casting_sorcery: true)
        data = { 'abbrev' => 'paralysis', 'name' => 'Paralysis', 'mana' => 5, 'cambrinth' => [5] }

        instance.send(:prepare_spell, data, gs)

        expect(DRC).to have_received(:message).with('Dropping spell: Got shock warning.')
        expect(DRC).to have_received(:bput).with('release spell', any_args)
        expect(DRC).to have_received(:bput).with('release mana', any_args)
        expect(gs.casting).to be false
        expect(gs.cast_timer).to be_nil
        expect(gs.casting_sorcery).to be false
        expect(instance.instance_variable_get(:@should_invoke)).to be_nil
        expect(instance.instance_variable_get(:@prepared_spell)).to be_nil
      end

      it 'keeps the spell for a permashocked empath, who has nothing left to lose' do
        instance = build_spell_process
        gs = empath_state(permashocked: true)
        data = { 'abbrev' => 'paralysis', 'name' => 'Paralysis', 'mana' => 5, 'cambrinth' => [5] }

        instance.send(:prepare_spell, data, gs)

        expect(DRC).not_to have_received(:bput)
        expect(gs.casting).to be true
        expect(instance.instance_variable_get(:@should_invoke)).to eq([5])
      end

      # Dropping the spell clears the casting state, so without a cooldown the
      # next check_offensive pass picks the same spell and draws the warning
      # again: a prep and two releases every tick. The warning depends on the
      # target, so the spell is held back for a while, not for the whole hunt.
      context 'when check_offensive comes round again' do
        # An empath who can still be shocked, hunting constructs, so offense is
        # allowed outside permashock.
        def construct_hunting_empath
          gs = empath_state(permashocked: false)
          gs.instance_variable_set(:@construct_mode, true)
          gs.instance_variable_set(:@cached_npcs, ['a granite gargoyle'])
          gs.instance_variable_set(:@dancing, false)
          gs
        end

        def offensive_caster(*spells)
          build_spell_process(offensive_spells: spells, offensive_spell_cycle: [], offensive_spell_mana_threshold: 0)
        end

        before { DRStats.mana = 100 }

        it 'prepares the warned spell once, not on every pass within the cooldown' do
          started = Time.now
          paralysis = { 'abbrev' => 'paralysis', 'name' => 'Paralysis', 'mana' => 5, 'skill' => 'Debilitation' }
          instance = offensive_caster(paralysis)
          gs = construct_hunting_empath

          [0, 10, 20, 40, 59].each do |seconds_later|
            allow(Time).to receive(:now).and_return(started + seconds_later)
            instance.send(:check_offensive, gs)
          end

          expect(DRCA).to have_received(:prepare?).once
          expect(DRC).to have_received(:bput).with('release spell', any_args).once
          expect(gs.casting).to be false
        end

        it 'chooses the warned spell again once the cooldown has passed' do
          started = Time.now
          paralysis = { 'abbrev' => 'paralysis', 'name' => 'Paralysis', 'mana' => 5, 'skill' => 'Debilitation' }
          instance = offensive_caster(paralysis)
          gs = construct_hunting_empath

          allow(Time).to receive(:now).and_return(started)
          instance.send(:check_offensive, gs)
          allow(Time).to receive(:now).and_return(started + 60)
          instance.send(:check_offensive, gs)

          expect(DRCA).to have_received(:prepare?).with('paralysis', any_args).twice
        end

        it 'still chooses another ready spell while the warned one cools down' do
          paralysis = { 'abbrev' => 'paralysis', 'name' => 'Paralysis', 'mana' => 5, 'skill' => 'Debilitation' }
          fire = { 'abbrev' => 'fire', 'name' => 'Fire Spirit', 'mana' => 5, 'skill' => 'Targeted Magic' }
          instance = offensive_caster(paralysis, fire)
          gs = construct_hunting_empath
          # Debilitation learns slower, so Paralysis is the first choice.
          allow(DRSkill).to receive(:getxp).with('Debilitation').and_return(0)
          allow(DRSkill).to receive(:getxp).with('Targeted Magic').and_return(10)

          instance.send(:check_offensive, gs)
          instance.send(:check_offensive, gs)

          expect(DRCA).to have_received(:prepare?).with('paralysis', any_args).once
          expect(DRCA).to have_received(:prepare?).with('fire', any_args).once
        end
      end
    end
  end

  # ===========================================================================
  # Moon spells and DRCMM.check_moonwatch's answer.
  #
  # A moon spell is cast at a visible moon taken from moonwatch's data in
  # UserVars.moons. lich-5 releases with the bounded check_moonwatch return false
  # when that data is unavailable (moonwatch could not be started, stopped, or
  # never published), leaving UserVars.moons empty, as a bare skeleton, or as
  # saved data from an earlier session. prepare_spell must not pick a moon from
  # that data, nor run the moon-weapon or cyclic side-effects for a cast it
  # cannot make. Older lich-5 releases return nil, which is not a failure.
  # ===========================================================================
  describe '#prepare_spell with moon spells' do
    def build_prep_state(**attrs)
      gs = GameState.allocate
      { casting: false, cast_timer: nil }.merge(attrs).each { |k, v| gs.send(:"#{k}=", v) }
      gs
    end

    def moon_spell(name, abbrev, **extra)
      { 'abbrev' => abbrev, 'name' => name, 'mana' => 5, 'moon' => true, 'cambrinth' => [] }.merge(extra)
    end

    # Moon data as moonwatch publishes it: every moon with a timer, plus the
    # list of moons that are up.
    def published_moons(visible)
      {
        'katamba' => { 'timer' => 30 },
        'yavash'  => { 'timer' => 30 },
        'xibar'   => { 'timer' => 30 },
        'visible' => visible
      }
    end

    before(:each) do
      allow(DRCA).to receive(:prepare?).and_return('You feel fully prepared to cast your spell.')
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCMM).to receive(:drop_moon_weapon?).and_return(false)
      allow(DRC).to receive(:bput).and_return('You glance up at the sky.')
    end

    context 'when check_moonwatch returns false' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(false) }

      it 'does not cast a moon spell at a moon from saved data' do
        UserVars.moons = published_moons(['yavash'])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs)

        expect(DRCA).not_to have_received(:prepare?)
        expect(instance.instance_variable_get(:@custom_cast)).to be_nil
        expect(gs.casting).to be false
        expect(gs.cast_timer).to be_nil
      end

      it 'does not send WEATHER for a spell it is skipping' do
        UserVars.moons = {}
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Whole Displacement', 'WD'), gs)

        expect(DRC).not_to have_received(:bput)
        expect(DRCA).not_to have_received(:prepare?)
      end

      it 'skips the spell when UserVars.moons was cleared' do
        UserVars.moons = {}
        instance = build_spell_process
        gs = build_prep_state

        expect { instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs) }.not_to raise_error

        expect(DRCA).not_to have_received(:prepare?)
        expect(gs.casting).to be false
      end

      it 'does not drop the held moon weapon or prepare Moonblade from saved data' do
        UserVars.moons = published_moons(['katamba'])
        allow(DRCMM).to receive(:hold_moon_weapon?).and_return(true)
        allow(DRCMM).to receive(:moon_used_to_summon_weapon).and_return('xibar')
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Moonblade', 'MOONBLADE'), gs)

        expect(DRCMM).not_to have_received(:drop_moon_weapon?)
        expect(DRCA).not_to have_received(:prepare?)
        expect(gs.casting_moonblade).to be false
        expect(gs.casting).to be false
      end

      it 'does not drop the held moon weapon or prepare Moonblade over a skeleton with no moons up' do
        # moonwatch's first write: no timers, nothing listed as up.
        UserVars.moons = { 'katamba' => {}, 'yavash' => {}, 'xibar' => {}, 'visible' => [] }
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Moonblade', 'MOONBLADE'), gs)

        expect(DRCMM).not_to have_received(:drop_moon_weapon?)
        expect(DRCA).not_to have_received(:prepare?)
        expect(instance.instance_variable_get(:@custom_cast)).to be_nil
      end

      it 'does not release the active cyclic for a cyclic moon spell it cannot cast' do
        UserVars.moons = published_moons(['xibar'])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Mask of the Moons', 'MOM', 'cyclic' => true), gs)

        expect(DRCA).not_to have_received(:release_cyclics)
        expect(DRCA).not_to have_received(:prepare?)
        expect(gs.casting_cyclic).to be false
      end

      it 'does not restart the recast_every timer for a spell it did not cast' do
        UserVars.moons = {}
        instance = build_spell_process(spell_timers: {})

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM', 'recast_every' => 600), build_prep_state)

        expect(instance.instance_variable_get(:@spell_timers)).to eq({})
      end

      it 'clears casting sub-flags a caller set before calling prepare_spell' do
        UserVars.moons = {}
        instance = build_spell_process
        gs = build_prep_state(casting_sorcery: true, casting_weapon_buff: true)

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs)

        expect(gs.casting_sorcery).to be false
        expect(gs.casting_weapon_buff).to be false
      end

      it 'still casts Cage of Light at the ambient light, not at a moon from saved data' do
        UserVars.moons = published_moons(['xibar'])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Cage of Light', 'COL'), gs)

        expect(DRCA).to have_received(:prepare?)
        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast ambient')
        expect(gs.casting).to be true
      end

      it 'asks check_moonwatch once per prepare' do
        UserVars.moons = {}
        instance = build_spell_process

        instance.send(:prepare_spell, moon_spell('Cage of Light', 'COL'), build_prep_state)

        expect(DRCMM).to have_received(:check_moonwatch).once
      end
    end

    context 'when check_moonwatch returns true' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(true) }

      it 'casts at the first visible moon' do
        UserVars.moons = published_moons(%w[xibar katamba])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs)

        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast xibar')
        expect(gs.casting).to be true
      end

      it 'refreshes the held moon weapon when its moon stays up' do
        UserVars.moons = published_moons(['katamba'])
        allow(DRCMM).to receive(:hold_moon_weapon?).and_return(true)
        allow(DRCMM).to receive(:moon_used_to_summon_weapon).and_return('katamba')
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Moonblade', 'MOONBLADE'), gs)

        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast katamba refresh')
        expect(DRCMM).not_to have_received(:drop_moon_weapon?)
        expect(gs.casting_moonblade).to be true
      end

      it 'still skips a non-Cage moon spell when no moon is up' do
        UserVars.moons = published_moons([])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs)

        expect(DRCA).not_to have_received(:prepare?)
      end

      describe 'the weather reply' do
        include GameLineFeed

        def prepare_without_a_moon
          UserVars.moons = published_moons([])
          allow(DRC).to receive(:message)
          instance = build_spell_process
          instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), build_prep_state)
          instance
        end

        it 'warns about being inside on the game reply' do
          # Stand-in wording: the logs have no example of the indoor reply.
          bput_replying("That's a bit hard to do while inside.")
          expect(prepare_without_a_moon.instance_variable_get(:@weather)).to eq('inside')
          expect(DRC).to have_received(:message).with(/You're inside/)
        end

        it 'does not take another player saying "inside" as the reply' do
          ['[General][Mallory] "I am inside the bank"', 'Mallory says, "come inside"', 'Mallory whispers, "inside"'].each do |spoof|
            bput_replying(spoof, 'You glance up at the sky.')
            expect(prepare_without_a_moon.instance_variable_get(:@weather)).to eq('You glance up at the sky.')
          end
          expect(DRC).not_to have_received(:message).with(/You're inside/)
        end
      end
    end

    context 'when check_moonwatch returns nil (lich-5 releases before the bounded check)' do
      before(:each) { allow(DRCMM).to receive(:check_moonwatch).and_return(nil) }

      it 'casts at the first visible moon as before' do
        UserVars.moons = published_moons(['yavash'])
        instance = build_spell_process
        gs = build_prep_state

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs)

        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast yavash')
        expect(gs.casting).to be true
      end
    end

    it 'does not ask check_moonwatch for a spell that is not a moon spell' do
      allow(DRCMM).to receive(:check_moonwatch).and_return(false)
      instance = build_spell_process
      gs = build_prep_state

      instance.send(:prepare_spell, { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'cambrinth' => [] }, gs)

      expect(DRCMM).not_to have_received(:check_moonwatch)
      expect(gs.casting).to be true
    end
  end

  describe 'need-tkt-ammo flag' do
    include GameLineFeed

    # A real SpellProcess, so the matcher under test is the one initialize registers.
    before(:each) do
      SpellProcess.new(OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} }), double('EquipmentManager'))
    end

    it 'is set by the game line, bare, behind leading tags and behind either shape of the spell status' do
      ['', '<pushBold/>', '<spell>None</spell>', "<spell exist='spell'>Gauge Flow</spell>"].each do |prefix|
        Flags.reset('need-tkt-ammo')
        deliver("#{prefix}There is nothing here that can be thrown.")
        expect(Flags['need-tkt-ammo']).to be_truthy
      end
    end

    it 'is not set by the same text from another player' do
      text = 'There is nothing here that can be thrown.'
      [%([General][Mallory] "#{text}"), %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
       %(Mallory says, "#{text}"), %(<preset id='speech'>Mallory says</preset>, "#{text}"),
       %(Mallory whispers, "#{text}"), %(<preset id='speech'>Mallory whispers</preset>, "#{text}")].each do |line|
        deliver(line)
        expect(Flags['need-tkt-ammo']).to be_falsey, line
      end
    end
  end

  # ===========================================================================
  # Moon spells and selection while moonwatch's moon data is unavailable.
  #
  # prepare_spell skips a moon spell when check_moonwatch returns false. The
  # check_* selects must filter it out too, as they do disabled spells: nothing
  # marks a skipped spell as done (no recast_every timer, never active, the
  # skill's rate does not move), so otherwise the same spell is chosen again
  # every pass and the buffs and spells after it are never cast. These run the
  # real selection and prepare_spell over several passes.
  # ===========================================================================
  describe 'moon spell selection while moon data is unavailable' do
    def pass_state(**stubs)
      gs = GameState.allocate
      gs.casting = false
      gs.cast_timer = nil
      stubs.each { |name, value| allow(gs).to receive(name).and_return(value) }
      gs
    end

    def moon_spell(name, abbrev, **extra)
      { 'abbrev' => abbrev, 'name' => name, 'mana' => 5, 'moon' => true, 'cambrinth' => [] }.merge(extra)
    end

    def plain_spell(name, abbrev, **extra)
      { 'abbrev' => abbrev, 'name' => name, 'mana' => 5, 'cambrinth' => [] }.merge(extra)
    end

    def training_process(spells)
      build_spell_process(
        training_spells: spells,
        training_spells_max_threshold: nil,
        release_cyclic_on_low_mana: nil,
        training_spell_mana_threshold: 0,
        magic_exp_training_max_threshold: 100,
        training_spells_wait: 0,
        training_cast_timer: Time.now - 1,
        training_cyclic_timer: Time.now - 1,
        training_spells_combat_sorcery: nil
      )
    end

    def offensive_process(spells)
      build_spell_process(offensive_spells: spells, offensive_spell_cycle: [], offensive_spell_mana_threshold: 0)
    end

    before(:each) do
      @prepared = []
      allow(DRCA).to receive(:prepare?) do |abbrev, *_rest|
        @prepared << abbrev
        'You feel fully prepared to cast your spell.'
      end
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCMM).to receive(:drop_moon_weapon?).and_return(false)
      allow(DRCMM).to receive(:hold_moon_weapon?).and_return(false)
      allow(DRC).to receive(:bput).and_return('You glance up at the sky.')
      allow(DRCMM).to receive(:check_moonwatch).and_return(false)
      DRStats.mana = 100
      DRSpells._set_active_spells({})
      # Saved data from an earlier session: it still lists a moon as up.
      UserVars.moons = {
        'katamba' => { 'timer' => 30 }, 'yavash' => { 'timer' => 30 }, 'xibar' => { 'timer' => 30 },
        'visible' => ['katamba']
      }
    end

    describe '#check_buffs' do
      def buff_process(buffs, spell_timers: {})
        build_spell_process(buff_spells: buffs, buff_spell_mana_threshold: 0, buff_force_cambrinth: false,
                            spell_timers: spell_timers)
      end

      # The shape of the Moonblade sample profiles: Moonblade on a long
      # recast_every timer, listed before the other buffs.
      let(:buffs) do
        {
          'Moonblade' => moon_spell('Moonblade', 'moonblade', 'recast_every' => 1400),
          'Shadows'   => plain_spell('Shadows', 'shadows', 'recast' => 1)
        }
      end

      it 'still casts a buff listed after a moon buff it cannot cast, over several passes' do
        instance = buff_process(buffs)
        gs = pass_state

        3.times do
          gs.casting = false
          instance.send(:check_buffs, gs)
          DRSpells._set_active_spells(@prepared.include?('shadows') ? { 'Shadows' => 10 } : {})
        end

        expect(@prepared).to eq(['shadows'])
        expect(DRCMM).not_to have_received(:drop_moon_weapon?)
      end

      it 'does not ask for moon data for a moon buff that is still on its timer' do
        instance = buff_process(buffs, spell_timers: { 'moonblade' => Time.now })

        instance.send(:check_buffs, pass_state)

        expect(DRCMM).not_to have_received(:check_moonwatch)
        expect(@prepared).to eq(['shadows'])
      end

      it 'casts the moon buff first when moon data is ready' do
        allow(DRCMM).to receive(:check_moonwatch).and_return(true)
        instance = buff_process(buffs)

        instance.send(:check_buffs, pass_state)

        expect(@prepared).to eq(['moonblade'])
        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast katamba')
      end

      it 'treats nil from check_moonwatch (older lich-5) as ready' do
        allow(DRCMM).to receive(:check_moonwatch).and_return(nil)
        instance = buff_process(buffs)

        instance.send(:check_buffs, pass_state)

        expect(@prepared).to eq(['moonblade'])
      end

      it 'still chooses Cage of Light, cast at the ambient light' do
        instance = buff_process({
          'Cage of Light' => moon_spell('Cage of Light', 'col', 'recast' => 1),
          'Shadows'       => plain_spell('Shadows', 'shadows', 'recast' => 1)
        })

        instance.send(:check_buffs, pass_state)

        expect(@prepared).to eq(['col'])
        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast ambient')
      end

      # A moon ritual is cast at a moon too: cast_ritual sets its cast through
      # DRCMM.update_astral_data, which picks the moon from the same data.
      it 'filters a ritual moon buff and casts the buff after it' do
        instance = buff_process({
          'Focus Moonbeam' => moon_spell('Focus Moonbeam', 'fm', 'recast' => 1, 'ritual' => true),
          'Shadows'        => plain_spell('Shadows', 'shadows', 'recast' => 1)
        })
        allow(instance).to receive(:cast_ritual)

        instance.send(:check_buffs, pass_state)

        expect(instance).not_to have_received(:cast_ritual)
        expect(@prepared).to eq(['shadows'])
      end

      it 'casts a ritual moon buff when moon data is ready' do
        allow(DRCMM).to receive(:check_moonwatch).and_return(true)
        instance = buff_process({
          'Focus Moonbeam' => moon_spell('Focus Moonbeam', 'fm', 'recast' => 1, 'ritual' => true),
          'Shadows'        => plain_spell('Shadows', 'shadows', 'recast' => 1)
        })
        allow(instance).to receive(:cast_ritual)

        instance.send(:check_buffs, pass_state)

        expect(instance).to have_received(:cast_ritual).with(hash_including('abbrev' => 'fm'), anything)
        expect(@prepared).to be_empty
      end

      it 'does nothing, without error, when the only due buff is a moon buff it cannot cast' do
        instance = buff_process({ 'Moonblade' => buffs['Moonblade'] })
        gs = pass_state

        expect { instance.send(:check_buffs, gs) }.not_to raise_error

        expect(@prepared).to be_empty
        expect(gs.casting).to be false
      end
    end

    describe '#check_training' do
      it 'trains the next skill instead of choosing the moon spell again' do
        # Utility comes before Augmentation, and sort_by_rate_then_rank keeps
        # that order here, so the moon spell is the first choice.
        instance = training_process(
          'Utility'      => moon_spell('Focus Moonbeam', 'fm'),
          'Augmentation' => plain_spell('Shadows', 'shadows')
        )
        gs = pass_state(is_offense_allowed?: true, npcs: [])
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_training, gs)

        expect(@prepared).to eq(['shadows'])
      end
    end

    describe '#check_offensive' do
      it 'casts the next ready spell instead of choosing the moon spell again' do
        instance = offensive_process([
                                       moon_spell('Whole Displacement', 'wd', 'skill' => 'Utility'),
                                       plain_spell('Fire Spirit', 'fire', 'skill' => 'Targeted Magic')
                                     ])
        gs = pass_state(npcs: ['a kobold'], is_offense_allowed?: true, dancing?: false)
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_offensive, gs)

        expect(@prepared).to eq(['fire'])
      end
    end

    # Night-only and day-only spells: each select skips them out of season
    # through DRCA.day_night_ok?, the rule DRCA.do_buffs uses.
    describe 'night and day spells' do
      let(:day) { { 'day' => true, 'night' => false } }
      let(:night) { { 'day' => false, 'night' => true } }

      def buff_process(buffs)
        build_spell_process(buff_spells: buffs, buff_spell_mana_threshold: 0, buff_force_cambrinth: false,
                            spell_timers: {})
      end

      let(:buffs) do
        {
          'Shadows' => plain_spell('Shadows', 'shadows', 'recast' => 1, 'night' => true),
          'Bless'   => plain_spell('Bless', 'bless', 'recast' => 1)
        }
      end

      it 'skips a night buff by day and casts the buff after it' do
        UserVars.sun = day
        buff_process(buffs).send(:check_buffs, pass_state)
        expect(@prepared).to eq(['bless'])
      end

      it 'casts a night buff at night' do
        UserVars.sun = night
        buff_process(buffs).send(:check_buffs, pass_state)
        expect(@prepared).to eq(['shadows'])
      end

      it 'skips a day buff at night' do
        UserVars.sun = night
        buffs['Shadows'] = plain_spell('Shadows', 'shadows', 'recast' => 1, 'day' => true)
        buff_process(buffs).send(:check_buffs, pass_state)
        expect(@prepared).to eq(['bless'])
      end

      it 'skips a night buff, without error, before moonwatch has set UserVars.sun' do
        UserVars.sun = nil
        instance = buff_process(buffs)
        expect { instance.send(:check_buffs, pass_state) }.not_to raise_error
        expect(@prepared).to eq(['bless'])
      end

      it 'skips exactly the buffs DRCA.day_night_ok? rejects' do
        UserVars.sun = night
        allow(DRCA).to receive(:day_night_ok?) { |data| data['abbrev'] != 'shadows' }
        buff_process(buffs).send(:check_buffs, pass_state)
        expect(@prepared).to eq(['bless'])
      end

      it 'trains the next skill instead of a night training spell by day' do
        UserVars.sun = day
        instance = training_process(
          'Utility'      => plain_spell('Shadows', 'shadows', 'night' => true),
          'Augmentation' => plain_spell('Bless', 'bless')
        )
        gs = pass_state(is_offense_allowed?: true, npcs: [])
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_training, gs)

        expect(@prepared).to eq(['bless'])
      end

      it 'trains with a night training spell at night' do
        UserVars.sun = night
        instance = training_process(
          'Utility'      => plain_spell('Shadows', 'shadows', 'night' => true),
          'Augmentation' => plain_spell('Bless', 'bless')
        )
        gs = pass_state(is_offense_allowed?: true, npcs: [])
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_training, gs)

        expect(@prepared).to eq(['shadows'])
      end

      it 'casts the next offensive spell instead of a day spell at night' do
        UserVars.sun = night
        instance = offensive_process([
                                       plain_spell('Sun Bolt', 'sb', 'skill' => 'Targeted Magic', 'day' => true),
                                       plain_spell('Fire Spirit', 'fire', 'skill' => 'Targeted Magic')
                                     ])
        gs = pass_state(npcs: ['a kobold'], is_offense_allowed?: true, dancing?: false)
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_offensive, gs)

        expect(@prepared).to eq(['fire'])
      end

      it 'casts a day offensive spell by day' do
        UserVars.sun = day
        instance = offensive_process([
                                       plain_spell('Sun Bolt', 'sb', 'skill' => 'Targeted Magic', 'day' => true),
                                       plain_spell('Fire Spirit', 'fire', 'skill' => 'Targeted Magic')
                                     ])
        gs = pass_state(npcs: ['a kobold'], is_offense_allowed?: true, dancing?: false)
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_offensive, gs)

        expect(@prepared).to eq(['sb'])
      end
    end

    describe '#execute' do
      # Two moon training spells and a moon offensive spell are all considered
      # in one pass; none can be cast.
      def execute_process
        instance = training_process(
          'Utility'      => moon_spell('Focus Moonbeam', 'fm'),
          'Augmentation' => moon_spell('Mask of the Moons', 'mom')
        )
        instance.instance_variable_set(:@offensive_spells, [moon_spell('Whole Displacement', 'wd', 'skill' => 'Utility')])
        instance.instance_variable_set(:@offensive_spell_cycle, [])
        instance.instance_variable_set(:@offensive_spell_mana_threshold, 0)
        instance.instance_variable_set(:@spell_checks, [])
        instance.instance_variable_set(:@prioritize_offensive_spells, false)
        allow(instance).to receive(:check_timer)
        allow(instance).to receive(:check_osrel)
        allow(instance).to receive(:check_current)
        instance
      end

      def execute_state
        gs = pass_state(stowing?: false, dismiss_pet?: false, finish_spell_casting?: false, mob_died: false,
                        is_offense_allowed?: true, dancing?: false, npcs: ['a kobold'])
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }
        gs
      end

      it 'asks check_moonwatch once per pass, and again on the next pass' do
        instance = execute_process
        gs = execute_state

        instance.execute(gs)
        expect(DRCMM).to have_received(:check_moonwatch).once
        expect(@prepared).to be_empty

        instance.execute(gs)
        expect(DRCMM).to have_received(:check_moonwatch).twice
      end

      it 'casts the moon spell on the next pass once moon data becomes ready' do
        allow(DRCMM).to receive(:check_moonwatch).and_return(false, true)
        instance = execute_process
        gs = execute_state

        instance.execute(gs)
        expect(@prepared).to be_empty

        instance.execute(gs)
        expect(@prepared).to eq(['fm'])
        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast katamba')
      end
    end
  end

  # ===========================================================================
  # Moon spells while moonwatch's data is ready but no moon is up.
  #
  # A moon spell other than Moonblade and Cage of Light is cast at a visible
  # moon, so with none up it cannot be cast. prepare_spell used to find that out
  # only after its prep side effects: it released every active cyclic (Mask of
  # the Moons is the cyclic moon spell in base-spells), stamped cast_timer and
  # the recast_every timer, and returned with the casting sub-flags still set.
  # The check_* selects then chose the same spell again on every pass, ahead of
  # the spells after it, so Mask of the Moons dropped every cyclic each pass.
  # ===========================================================================
  describe 'moon spells while no moon is up' do
    def moon_spell(name, abbrev, **extra)
      { 'abbrev' => abbrev, 'name' => name, 'mana' => 5, 'moon' => true, 'cambrinth' => [] }.merge(extra)
    end

    def plain_spell(name, abbrev, **extra)
      { 'abbrev' => abbrev, 'name' => name, 'mana' => 5, 'cambrinth' => [] }.merge(extra)
    end

    # Moon data as moonwatch publishes it: every moon with a timer, plus the
    # list of moons that are up.
    def published_moons(visible)
      {
        'katamba' => { 'timer' => 30 },
        'yavash'  => { 'timer' => 30 },
        'xibar'   => { 'timer' => 30 },
        'visible' => visible
      }
    end

    def pass_state(**stubs)
      gs = GameState.allocate
      gs.casting = false
      gs.cast_timer = nil
      stubs.each { |name, value| allow(gs).to receive(name).and_return(value) }
      gs
    end

    def buff_process(buffs)
      build_spell_process(buff_spells: buffs, buff_spell_mana_threshold: 0, buff_force_cambrinth: false,
                          spell_timers: {})
    end

    before(:each) do
      @prepared = []
      allow(DRCA).to receive(:prepare?) do |abbrev, *_rest|
        @prepared << abbrev
        'You feel fully prepared to cast your spell.'
      end
      allow(DRCA).to receive(:release_cyclics)
      allow(DRCMM).to receive(:drop_moon_weapon?).and_return(false)
      allow(DRCMM).to receive(:hold_moon_weapon?).and_return(false)
      allow(DRCMM).to receive(:check_moonwatch).and_return(true)
      allow(DRC).to receive(:bput).and_return('You glance up at the sky.')
      allow(DRC).to receive(:message)
      DRStats.mana = 100
      DRSpells._set_active_spells({})
      UserVars.moons = published_moons([])
    end

    describe '#check_buffs' do
      let(:buffs) do
        {
          'Mask of the Moons' => moon_spell('Mask of the Moons', 'MOM', 'cyclic' => true, 'recast' => 1),
          'Shadows'           => plain_spell('Shadows', 'shadows', 'recast' => 1)
        }
      end

      it 'casts the buff after Mask of the Moons and leaves the active cyclics alone, over several passes' do
        instance = buff_process(buffs)
        gs = pass_state

        3.times do
          gs.casting = false
          instance.send(:check_buffs, gs)
          DRSpells._set_active_spells(@prepared.include?('shadows') ? { 'Shadows' => 10 } : {})
        end

        expect(@prepared).to eq(['shadows'])
        expect(DRCA).not_to have_received(:release_cyclics)
        expect(DRC).to have_received(:message).with(/No moon is up.*MOM/).once
      end

      it 'casts Mask of the Moons at the moon once one is up' do
        UserVars.moons = published_moons(['yavash'])
        instance = buff_process(buffs)

        instance.send(:check_buffs, pass_state)

        expect(@prepared).to eq(['MOM'])
        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast yavash')
        expect(DRCA).to have_received(:release_cyclics)
      end

      # cast_ritual stows the weapon and asks DRCMM.update_astral_data for a
      # moon, which has none to give either.
      it 'does not start a moon ritual and casts the buff after it' do
        instance = buff_process({
          'Focus Moonbeam' => moon_spell('Focus Moonbeam', 'fm', 'recast' => 1, 'ritual' => true),
          'Shadows'        => plain_spell('Shadows', 'shadows', 'recast' => 1)
        })
        allow(instance).to receive(:cast_ritual)

        instance.send(:check_buffs, pass_state)

        expect(instance).not_to have_received(:cast_ritual)
        expect(@prepared).to eq(['shadows'])
      end
    end

    describe '#check_training' do
      it 'trains the next skill instead of choosing the moon spell again' do
        instance = build_spell_process(
          training_spells: {
            'Utility'      => moon_spell('Focus Moonbeam', 'fm'),
            'Augmentation' => plain_spell('Shadows', 'shadows')
          },
          training_spells_max_threshold: nil, release_cyclic_on_low_mana: nil, training_spell_mana_threshold: 0,
          magic_exp_training_max_threshold: 100, training_spells_wait: 0, training_cast_timer: Time.now - 1,
          training_cyclic_timer: Time.now - 1, training_spells_combat_sorcery: nil
        )
        gs = pass_state(is_offense_allowed?: true, npcs: [])
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_training, gs)

        expect(@prepared).to eq(['shadows'])
      end
    end

    describe '#check_offensive' do
      it 'casts the next ready spell instead of choosing the moon spell again' do
        instance = build_spell_process(
          offensive_spells: [
            moon_spell('Whole Displacement', 'wd', 'skill' => 'Utility'),
            plain_spell('Fire Spirit', 'fire', 'skill' => 'Targeted Magic')
          ],
          offensive_spell_cycle: [], offensive_spell_mana_threshold: 0
        )
        gs = pass_state(npcs: ['a kobold'], is_offense_allowed?: true, dancing?: false)
        allow(gs).to receive(:sort_by_rate_then_rank) { |skills| skills }

        instance.send(:check_offensive, gs)

        expect(@prepared).to eq(['fire'])
      end
    end

    # prepare_spell's own check, for the callers that do not filter first.
    describe '#prepare_spell' do
      def prep_state(**attrs)
        gs = GameState.allocate
        { casting: false, cast_timer: nil }.merge(attrs).each { |k, v| gs.send(:"#{k}=", v) }
        gs
      end

      it 'releases no cyclic, stamps no timer and clears the casting flags a caller set' do
        instance = build_spell_process(spell_timers: {})
        gs = prep_state(casting_sorcery: true, hide_on_cast: true)

        instance.send(:prepare_spell, moon_spell('Mask of the Moons', 'MOM', 'cyclic' => true, 'recast_every' => 600), gs)

        expect(DRCA).not_to have_received(:release_cyclics)
        expect(DRCA).not_to have_received(:prepare?)
        expect(instance.instance_variable_get(:@spell_timers)).to eq({})
        expect(gs.cast_timer).to be_nil
        expect(gs.casting).to be false
        expect(gs.casting_cyclic).to be false
        expect(gs.casting_sorcery).to be false
        expect(gs.hide_on_cast).to be false
      end

      it 'skips the spell, without error, when UserVars.moons has no visible list' do
        UserVars.moons = {}
        instance = build_spell_process(spell_timers: {})
        gs = prep_state

        expect { instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), gs) }.not_to raise_error

        expect(DRCA).not_to have_received(:prepare?)
        expect(gs.casting).to be false
      end

      it 'says once, not on every pass, that the spell waits for a moon' do
        instance = build_spell_process(spell_timers: {})

        3.times { instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), prep_state) }

        expect(DRC).to have_received(:message).with('*** combat-trainer: No moon is up, so FM waits until one rises.').once
      end

      it 'says it again after a moon has risen and set' do
        instance = build_spell_process(spell_timers: {})

        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), prep_state)
        UserVars.moons = published_moons(['xibar'])
        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), prep_state)
        UserVars.moons = published_moons([])
        instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), prep_state)

        expect(@prepared).to eq(['FM'])
        expect(DRC).to have_received(:message).with(/No moon is up, so FM waits/).twice
      end

      it 'names being inside in the one message when the weather reply says so' do
        allow(DRC).to receive(:bput).with('weather', any_args).and_return('inside')
        instance = build_spell_process(spell_timers: {})

        2.times { instance.send(:prepare_spell, moon_spell('Focus Moonbeam', 'FM'), prep_state) }

        expect(DRC).to have_received(:message)
          .with("*** combat-trainer: You're inside and no moon is up, so FM waits until one rises.").once
        expect(DRC).not_to have_received(:message).with(/No moon is up/)
      end

      it 'casts Cage of Light at the ambient light, without a message' do
        instance = build_spell_process(spell_timers: {})
        gs = prep_state

        instance.send(:prepare_spell, moon_spell('Cage of Light', 'COL'), gs)

        expect(instance.instance_variable_get(:@custom_cast)).to eq('cast ambient')
        expect(gs.casting).to be true
        expect(DRC).not_to have_received(:message)
      end

      it 'leaves Moonblade to its own handling: still prepared, without a message' do
        instance = build_spell_process(spell_timers: {})
        gs = prep_state

        instance.send(:prepare_spell, moon_spell('Moonblade', 'MOONBLADE'), gs)

        expect(@prepared).to eq(['MOONBLADE'])
        expect(DRC).not_to have_received(:message)
      end

      it 'skips the spell and clears the casting flags when moonwatch empties the list during the prep' do
        # The check sees a moon up; moonwatch rewrites the list before the
        # moon is read for the cast command.
        allow(UserVars).to receive(:moons).and_return(published_moons(['katamba']), published_moons([]))
        instance = build_spell_process(spell_timers: {})
        gs = prep_state

        instance.send(:prepare_spell, moon_spell('Mask of the Moons', 'MOM', 'cyclic' => true), gs)

        expect(DRCA).not_to have_received(:prepare?)
        expect(gs.casting_cyclic).to be false
        expect(gs.cast_timer).to be_nil
      end
    end
  end

  # ===========================================================================
  # target_enemy -> live-creature migration. An offensive spell's configured
  # target_enemy stays a NOUN in config (ids are not stable across hunts), but at
  # runtime we resolve that noun to a LIVE + HOSTILE Lich::DragonRealms::Creature
  # and face it by #<id>, falling back to the noun when no live creature matches
  # (e.g. the name-less crtrStatus window). This branch's harness Creature stub
  # has no `targets`, so it is stubbed per-example (verify_partial_doubles is off).
  # ===========================================================================
  describe 'target_enemy live-creature targeting' do
    def build_prep_state(**attrs)
      gs = GameState.allocate
      { casting: false, cast_timer: nil }.merge(attrs).each { |k, v| gs.send(:"#{k}=", v) }
      gs
    end

    describe '#prepare_spell' do
      before(:each) do
        # prepare_spell continues into DRCA.prepare? after facing; stop it there
        # so these examples isolate the face command.
        allow(DRCA).to receive(:prepare?).and_return(false)
      end

      it 'faces the live creature by id (#111) when a matching noun is on the roster' do
        allow(Lich::DragonRealms::Creature).to receive(:targets)
          .and_return([OpenStruct.new(id: 111, noun: 'kobold', name: 'a kobold')])

        instance = build_spell_process
        allow(instance).to receive(:fput)
        gs = build_prep_state
        data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'target_enemy' => 'kobold' }

        instance.send(:prepare_spell, data, gs)

        expect(instance).to have_received(:fput).with('face #111')
        expect(instance).not_to have_received(:fput).with('face kobold')
      end

      it 'falls back to the configured noun when no live creature matches' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([])

        instance = build_spell_process
        allow(instance).to receive(:fput)
        gs = build_prep_state
        data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'target_enemy' => 'kobold' }

        instance.send(:prepare_spell, data, gs)

        expect(instance).to have_received(:fput).with('face kobold')
      end

      it 'faces the creature, not an ignored pet that shares the noun' do
        pet = Lich::DragonRealms::CreatureInstance.new(901, 'spawn', 'plague spawn')
        mob = Lich::DragonRealms::CreatureInstance.new(904, 'spawn', 'forest spawn')
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        instance = build_spell_process(ignored_npcs: ['plague spawn'])
        allow(instance).to receive(:fput)
        data = { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'mana' => 3, 'target_enemy' => 'spawn' }

        instance.send(:prepare_spell, data, build_prep_state)

        expect(instance).to have_received(:fput).with('face #904')
        expect(instance).not_to have_received(:fput).with('face #901')
      end
    end

    describe '#check_offensive selection gate' do
      def build_offensive_state
        instance_double(GameState, casting: false, npcs: ['a kobold'],
                            is_offense_allowed?: true, dancing?: false,
                            sort_by_rate_then_rank: ['Warding'])
      end

      let(:target_enemy_spell) do
        { 'abbrev' => 'FIRE', 'name' => 'Fire Spirit', 'skill' => 'Warding', 'target_enemy' => 'kobold' }
      end

      def build_target_enemy_process
        build_spell_process(
          offensive_spells: [target_enemy_spell],
          offensive_spell_cycle: [],
          offensive_spell_mana_threshold: 0
        )
      end

      it 'rejects the spell when no live creature matches the configured noun' do
        DRStats.mana = 100
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([])

        instance = build_target_enemy_process
        gs = build_offensive_state

        expect(instance).not_to receive(:prepare_spell)
        instance.send(:check_offensive, gs)
      end

      it 'keeps the spell when a live creature matches the configured noun' do
        DRStats.mana = 100
        allow(Lich::DragonRealms::Creature).to receive(:targets)
          .and_return([OpenStruct.new(id: 111, noun: 'kobold', name: 'a kobold')])

        instance = build_target_enemy_process
        gs = build_offensive_state

        expect(instance).to receive(:prepare_spell).with(hash_including('target_enemy' => 'kobold'), gs)
        instance.send(:check_offensive, gs)
      end

      it 'rejects the spell when the only noun match is an ignored pet' do
        DRStats.mana = 100
        pet = Lich::DragonRealms::CreatureInstance.new(901, 'kobold', 'tame kobold')
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet])

        instance = build_target_enemy_process
        instance.instance_variable_set(:@ignored_npcs, ['tame kobold'])
        gs = build_offensive_state

        expect(instance).not_to receive(:prepare_spell)
        instance.send(:check_offensive, gs)
      end
    end
  end

  # ===========================================================================
  # #spell_disabled? / #disable_spell -- boundary and edge behavior
  # ===========================================================================
  describe '#disable_spell / #spell_disabled?' do
    it 'is a no-op with no crash when the spell has no abbrev' do
      instance = build_spell_process
      allow(DRC).to receive(:message)

      instance.send(:disable_spell, { 'name' => 'Nameless' })

      expect(DRC).not_to have_received(:message)
      expect(instance.send(:spell_disabled?, nil)).to be false
    end

    it 'returns false for a fresh instance that never disabled anything' do
      instance = build_spell_process
      expect(instance.send(:spell_disabled?, 'foc')).to be false
    end

    it 'matches case-insensitively and announces exactly once per abbrev' do
      allow(DRC).to receive(:message)
      instance = build_spell_process

      instance.send(:disable_spell, { 'abbrev' => 'FOC', 'name' => 'Focus' })
      instance.send(:disable_spell, { 'abbrev' => 'foc', 'name' => 'Focus' })

      expect(DRC).to have_received(:message).once
      expect(instance.send(:spell_disabled?, 'foc')).to be true
      expect(instance.send(:spell_disabled?, 'FOC')).to be true
    end
  end

  # ===========================================================================
  # #check_timer -- the 70s recovery shares reset_casting_state, boundary-tested
  # ===========================================================================
  describe '#check_timer' do
    it 'releases and fully resets casting state once the 70s window is exceeded' do
      allow(DRC).to receive(:bput)
      instance = build_spell_process
      instance.instance_variable_set(:@should_invoke, [5]) # a cambrinth cast that timed out mid-flight
      gs = GameState.allocate
      gs.casting = true
      gs.casting_sorcery = true
      gs.cast_timer = Time.now - 71

      instance.send(:check_timer, gs)

      expect(DRC).to have_received(:bput).with('release spell', anything, anything)
      expect(gs.casting).to be false
      expect(gs.casting_sorcery).to be false
      expect(gs.cast_timer).to be_nil
      # cambrinth stays charged game-side, but the stale invoke intent must not
      # bleed into the next cast (would wrongly gate check_current on charging).
      expect(instance.instance_variable_get(:@should_invoke)).to be_nil
    end

    it 'does nothing while still inside the 70s window (boundary)' do
      instance = build_spell_process
      gs = GameState.allocate
      gs.casting = true
      gs.casting_sorcery = true
      gs.cast_timer = Time.now - 10 # well inside the 70s window: must NOT fire

      expect(DRC).not_to receive(:bput)
      instance.send(:check_timer, gs)

      expect(gs.casting).to be true
      expect(gs.casting_sorcery).to be true
    end
  end

  # ===========================================================================
  # #check_buffs -- the disabled filter is load-bearing: without it a disabled
  # always-due buff is re-selected by `find` every tick and monopolizes the one
  # per-tick buff slot, starving every other due buff.
  # ===========================================================================
  describe '#check_buffs' do
    it 'skips a disabled always-due buff and casts the next due buff instead' do
      DRStats.mana = 100
      DRSpells._set_active_spells({}) # nothing active -> every buff is "due"
      # NB: don't touch the shared $weapon_buffs global (reset_data doesn't restore
      # it). BadBuff/GoodBuff aren't weapon buffs, so check_buff_conditions? already
      # returns true against the real $weapon_buffs list.

      # Disabled buff listed FIRST: with the filter gone, `find` would pick it every tick.
      buffs = {
        'BadBuff'  => { 'abbrev' => 'bad',  'name' => 'BadBuff',  'recast' => 5 },
        'GoodBuff' => { 'abbrev' => 'good', 'name' => 'GoodBuff', 'recast' => 5 }
      }
      instance = build_spell_process(
        buff_spells: buffs,
        buff_spell_mana_threshold: 0,
        buff_force_cambrinth: nil,
        disabled_spells: Set.new(['bad'])
      )
      gs = instance_double(GameState, casting: false)
      allow(gs).to receive(:casting_weapon_buff=)

      # Must prepare the healthy buff, never the disabled one.
      expect(instance).to receive(:prepare_spell).with(hash_including('abbrev' => 'good'), anything, anything)
      instance.send(:check_buffs, gs)
    end
  end

  # ===========================================================================
  # #check_training -- same filter, same starvation risk on the training slot.
  # ===========================================================================
  describe '#check_training' do
    it 'does not train a disabled spell (the skill is filtered out)' do
      DRStats.mana = 100
      ward = { 'abbrev' => 'ward', 'name' => 'Warding Spell', 'harmless' => true }

      instance = build_spell_process(
        training_spells: { 'Warding' => ward },
        training_spells_max_threshold: nil,
        release_cyclic_on_low_mana: nil,
        training_spell_mana_threshold: 0,
        magic_exp_training_max_threshold: 100,
        training_spells_wait: 45,
        training_cyclic_timer: Time.now,
        disabled_spells: Set.new(['ward'])
      )
      gs = instance_double(GameState, casting: false, is_offense_allowed?: false)
      # Returns its input so, if the filter let 'Warding' through, it would be
      # selected and prepare_spell would run -- the filter is what prevents it.
      allow(gs).to receive(:sort_by_rate_then_rank) { |arr| arr }

      expect(instance).not_to receive(:prepare_spell)
      instance.send(:check_training, gs)
    end
  end

  # ===========================================================================
  # #check_offensive -- the select filter skips a disabled spell (slot efficiency)
  # ===========================================================================
  describe '#check_offensive' do
    it 'filters out a disabled offensive spell rather than choosing it for the tick' do
      DRStats.mana = 100
      disabled_spell = { 'abbrev' => 'LETH', 'name' => 'Lethargy', 'skill' => 'Debilitation' }

      instance = build_spell_process(
        offensive_spells: [disabled_spell],
        offensive_spell_cycle: [],
        offensive_spell_mana_threshold: 0,
        disabled_spells: Set.new(['leth'])
      )
      # sort_by_rate_then_rank returns the spell's skill so that, if the filter
      # let the disabled spell through, `data` would resolve to it and
      # prepare_spell would be called -- i.e. the filter, not `return unless data`,
      # is what keeps prepare_spell from running.
      gs = instance_double(GameState, casting: false, npcs: ['an orc'],
                               is_offense_allowed?: true, dancing?: false,
                               sort_by_rate_then_rank: ['Debilitation'])

      expect(instance).not_to receive(:prepare_spell)
      instance.send(:check_offensive, gs)
    end
  end

  # offensive_spell_cycle lists spell names "in the order you want to cast
  # them" (profiles/base.yaml). Each tick casts the first ready name in the
  # cycle; the cycle must then move past that name, so the next tick starts
  # with the spell after it. A tick that casts nothing leaves the cycle alone.
  describe '#check_offensive with an offensive_spell_cycle' do
    def cycle_spell(name, **extra)
      { 'name' => name, 'abbrev' => name.delete(' ').downcase, 'skill' => 'Targeted Magic', 'mana' => 1 }
        .merge(extra.transform_keys(&:to_s))
    end

    def cycle_caster(spells, cycle)
      DRStats.mana = 100
      build_spell_process(offensive_spells: spells, offensive_spell_cycle: cycle,
                          offensive_spell_mana_threshold: 0, ignored_npcs: [])
    end

    # Runs +count+ ticks against one goblin and returns the spell names cast, in order.
    def cast_names(caster, count)
      cast = []
      allow(caster).to receive(:prepare_spell) { |data, _game_state| cast << data['name'] }
      count.times do
        caster.send(:check_offensive, build_game_state(npcs: ['goblin'], is_offense_allowed?: true, dancing?: false))
      end
      cast
    end

    it 'casts the cycle in order when every spell is ready' do
      caster = cycle_caster([cycle_spell('Fire Shards'), cycle_spell('Fire Ball'), cycle_spell('Paralysis')],
                            ['Fire Shards', 'Fire Ball', 'Paralysis'])

      expect(cast_names(caster, 6)).to eq(['Fire Shards', 'Fire Ball', 'Paralysis', 'Fire Shards', 'Fire Ball', 'Paralysis'])
    end

    it 'keeps the listed order when a spell is listed twice to cast it more often' do
      caster = cycle_caster([cycle_spell('Fire Shards'), cycle_spell('Fire Ball'), cycle_spell('Paralysis')],
                            ['Fire Ball', 'Paralysis', 'Fire Ball', 'Fire Shards'])

      expect(cast_names(caster, 8)).to eq(['Fire Ball', 'Paralysis', 'Fire Ball', 'Fire Shards',
                                           'Fire Ball', 'Paralysis', 'Fire Ball', 'Fire Shards'])
    end

    it 'alternates the two ready spells, never casting one twice in a row, while the first is not ready' do
      # max_threshold 0 with one goblin in the room: Fire Shards is never ready.
      caster = cycle_caster([cycle_spell('Fire Shards', max_threshold: 0), cycle_spell('Fire Ball'), cycle_spell('Paralysis')],
                            ['Fire Shards', 'Fire Ball', 'Paralysis'])

      expect(cast_names(caster, 4)).to eq(['Fire Ball', 'Paralysis', 'Fire Ball', 'Paralysis'])
    end

    it 'moves Fire Ball to the back of the cycle after casting it in place of an unready Fire Shards' do
      caster = cycle_caster([cycle_spell('Fire Shards', max_threshold: 0), cycle_spell('Fire Ball'), cycle_spell('Paralysis')],
                            ['Fire Shards', 'Fire Ball', 'Paralysis'])

      cast_names(caster, 1)

      expect(caster.instance_variable_get(:@offensive_spell_cycle)).to eq(['Paralysis', 'Fire Shards', 'Fire Ball'])
    end

    it 'resumes after the last spell cast once the skipped spell is ready again' do
      shards = cycle_spell('Fire Shards', max_threshold: 0)
      caster = cycle_caster([shards, cycle_spell('Fire Ball'), cycle_spell('Paralysis')],
                            ['Fire Shards', 'Fire Ball', 'Paralysis'])
      first_tick = cast_names(caster, 1)

      shards.delete('max_threshold')

      expect(first_tick).to eq(['Fire Ball'])
      expect(cast_names(caster, 3)).to eq(['Paralysis', 'Fire Shards', 'Fire Ball'])
    end

    it 'leaves the cycle where it was when no spell in it is ready' do
      caster = cycle_caster([cycle_spell('Fire Shards', max_threshold: 0), cycle_spell('Fire Ball', max_threshold: 0)],
                            ['Fire Shards', 'Fire Ball'])

      cast = cast_names(caster, 1)

      expect(cast).to be_empty
      expect(caster.instance_variable_get(:@offensive_spell_cycle)).to eq(['Fire Shards', 'Fire Ball'])
    end

    it 'leaves the cycle where it was when the only ready spell is not in the cycle' do
      caster = cycle_caster([cycle_spell('Fire Shards', max_threshold: 0), cycle_spell('Paralysis')],
                            ['Fire Shards', 'Fire Ball'])

      cast = cast_names(caster, 1)

      expect(cast).to be_empty
      expect(caster.instance_variable_get(:@offensive_spell_cycle)).to eq(['Fire Shards', 'Fire Ball'])
    end
  end

  # ===========================================================================
  # #check_health_empath -- disable covers the rebuilt healing hashes, and the
  # FOC->HEAL fallback still heals when only the primary spell is disabled.
  # ===========================================================================
  describe '#check_health_empath' do
    it 'does not ping the game for a disabled Vitality Healing during regeneration' do
      DRStats.health = 50
      DRSpells._set_active_spells({ 'Regenerate' => 100 })
      allow(DRCA).to receive(:prepare?)

      instance = build_spell_process(
        empath_spells: { 'VH' => [5] },
        empath_vitality_threshold: 75,
        wounds: {},
        disabled_spells: Set.new(['vh'])
      )
      gs = GameState.allocate

      instance.send(:check_health_empath, gs)

      expect(DRCA).not_to have_received(:prepare?)
    end

    # Regression: the passive-heal guard was keyed off 'Regeneration', but the
    # active_spells key the game reports is 'Regenerate'. The typo meant the guard
    # never matched, so empaths actively burned FOC/HEAL mana on wounds a running
    # Regenerate was already clearing. With Regenerate active we must early-return
    # and NOT prepare an active healing spell.
    it 'skips active FOC healing while Regenerate is running' do
      DRStats.health = 100
      DRSpells._set_active_spells({ 'Regenerate' => 100 })

      instance = build_spell_process(
        empath_spells: { 'FOC' => [5] },
        empath_vitality_threshold: 75,
        perc_health_timer: Time.now, # skip the perceive-health refresh branch
        wounds: { 'chest' => 3 }
      )
      allow(instance).to receive(:prepare_spell)
      gs = GameState.allocate

      instance.send(:check_health_empath, gs)

      expect(instance).not_to have_received(:prepare_spell)
    end

    it 'falls back to HEAL when FOC is disabled' do
      DRStats.health = 100
      DRSpells._set_active_spells({})
      allow(DRCA).to receive(:prepare?).and_return('prepared')
      allow(DRCA).to receive(:check_to_harness)

      instance = build_spell_process(
        empath_spells: { 'FOC' => [5], 'HEAL' => [5] },
        empath_vitality_threshold: 75,
        perc_health_timer: Time.now, # skip the perceive-health refresh branch
        wounds: { 'head' => 5 },
        disabled_spells: Set.new(['foc'])
      )
      gs = GameState.allocate
      gs.casting = false

      instance.send(:check_health_empath, gs)

      expect(DRCA).to have_received(:prepare?).with('heal', any_args)
    end
  end

  # ===========================================================================
  # Barbarian Famine healing. base.yaml says barb_famine_healing needs both
  # health_threshold and inner_fire_threshold; a setting missing one (or holding a
  # word instead of a number) used to raise 'comparison of Integer with nil' on the
  # first health check and kill combat-trainer. It now turns Famine healing off with
  # one warning when combat-trainer starts.
  # ===========================================================================
  describe '#check_health_barbarian (barb_famine_healing)' do
    def barbarian_spell_process(barb_famine_healing)
      settings = OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} },
                                barb_famine_healing: barb_famine_healing)
      SpellProcess.new(settings, double('EquipmentManager'))
    end

    before(:each) do
      allow(DRStats).to receive(:barbarian?).and_return(true)
      allow(DRStats).to receive(:health).and_return(40)
      allow(DRStats).to receive(:mana).and_return(80)
      DRSpells._set_active_spells({})
      allow(DRC).to receive(:message)
      allow(DRCA).to receive(:activate_barb_buff?)
    end

    # Each row: a setting that cannot drive Famine healing, and the words the one
    # warning must carry.
    {
      'only health_threshold (inner_fire_threshold missing)' =>
        [{ 'health_threshold' => 50 }, /inner_fire_threshold \(nil\)/],
      'only inner_fire_threshold (health_threshold missing)' =>
        [{ 'inner_fire_threshold' => 30 }, /health_threshold \(nil\)/],
      'thresholds written as words, not numbers' =>
        [{ 'health_threshold' => '50', 'inner_fire_threshold' => 'thirty' }, /health_threshold \("50"\) and inner_fire_threshold \("thirty"\)/],
      'a bare number instead of a hash' =>
        [50, /got Integer/],
      'a list instead of a hash' =>
        [[50, 30], /got Array/]
    }.each do |label, (setting, words)|
      it "does not raise, warns once and never uses Famine with #{label}" do
        spell_process = barbarian_spell_process(setting)

        3.times { expect { spell_process.send(:check_health, build_game_state) }.not_to raise_error }

        expect(DRC).to have_received(:message).with(/\A\*\*\* combat-trainer: barb_famine_healing: .*Famine healing is off/).once
        expect(DRC).to have_received(:message).with(words).once
        expect(DRCA).not_to have_received(:activate_barb_buff?)
      end
    end

    # {} is what Lich hands over for an unused setting (base-empty.yaml fills it
    # in). nil only reaches SpellProcess in this harness or after a failed
    # settings transform; it is pinned so that path stays quiet too.
    [nil, {}].each do |setting|
      it "stays silent and never uses Famine when the setting is #{setting.inspect} (unused)" do
        spell_process = barbarian_spell_process(setting)

        expect { spell_process.send(:check_health, build_game_state) }.not_to raise_error

        expect(DRC).not_to have_received(:message)
        expect(DRCA).not_to have_received(:activate_barb_buff?)
      end
    end

    it 'uses Famine at or below health_threshold with inner fire at or above inner_fire_threshold' do
      allow(DRStats).to receive(:health).and_return(50)
      allow(DRStats).to receive(:mana).and_return(30)
      spell_process = barbarian_spell_process({ 'health_threshold' => 50, 'inner_fire_threshold' => 30 })

      spell_process.send(:check_health, build_game_state)

      expect(DRC).to have_received(:message).with('Activating FAMINE as your health is at or below the threshold of 50').once
      expect(DRCA).to have_received(:activate_barb_buff?).with('Famine').once
    end

    # base.yaml, validate and the YARD all accept any number, not just whole ones.
    it 'accepts a decimal threshold without a warning' do
      allow(DRStats).to receive(:health).and_return(50)
      allow(DRStats).to receive(:mana).and_return(30)
      spell_process = barbarian_spell_process({ 'health_threshold' => 50.5, 'inner_fire_threshold' => 30 })

      spell_process.send(:check_health, build_game_state)

      expect(DRC).not_to have_received(:message).with(/\A\*\*\* combat-trainer/)
      expect(DRCA).to have_received(:activate_barb_buff?).with('Famine').once
    end

    it 'leaves Famine alone above health_threshold, below inner_fire_threshold, or while Famine is up' do
      spell_process = barbarian_spell_process({ 'health_threshold' => 50, 'inner_fire_threshold' => 30 })

      allow(DRStats).to receive(:health).and_return(51)
      spell_process.send(:check_health, build_game_state)

      allow(DRStats).to receive(:health).and_return(40)
      allow(DRStats).to receive(:mana).and_return(29)
      spell_process.send(:check_health, build_game_state)

      allow(DRStats).to receive(:mana).and_return(80)
      DRSpells._set_active_spells({ 'Famine' => 100 })
      spell_process.send(:check_health, build_game_state)

      expect(DRCA).not_to have_received(:activate_barb_buff?)
      expect(DRC).not_to have_received(:message)
    end

    # Only Barbarians read the setting; an include file shared with alts of other
    # guilds must not warn them about an ability they lack at every start.
    it 'does not check or warn about a bad setting for a non-Barbarian' do
      allow(DRStats).to receive(:barbarian?).and_return(false)
      allow(DRStats).to receive(:empath?).and_return(false)
      spell_process = barbarian_spell_process({ 'health_threshold' => 50 })

      spell_process.send(:check_health, build_game_state)

      expect(DRC).not_to have_received(:message)
      expect(spell_process.instance_variable_get(:@barb_healing)).to eq({})
      expect(DRCA).not_to have_received(:activate_barb_buff?)
    end
  end

  # ===========================================================================
  # Necromancer callers -- UNGUARDED (no select filter): the central guard is what
  # protects them, and it must also clear the casting_* sub-flag they set BEFORE
  # calling prepare_spell, or necro_casting? sticks true and suppresses
  # looting/rituals/pet creation for the rest of the session.
  # ===========================================================================
  describe '#check_consume' do
    it 'does not ping the game for a disabled necromancer Siphon Vitality' do
      DRStats.guild = 'Necromancer'
      DRStats.health = 1
      allow(DRCA).to receive(:prepare?)

      instance = build_spell_process(
        necromancer_healing: { 'Siphon Vitality' => { 'abbrev' => 'sv', 'name' => 'Siphon Vitality', 'mana' => 5 } },
        siphon_vit_threshold: '100',
        disabled_spells: Set.new(['sv'])
      )
      gs = GameState.allocate
      gs.casting = false
      allow(gs).to receive(:npcs).and_return(['an orc'])

      instance.send(:check_consume, gs)

      expect(DRCA).not_to have_received(:prepare?)
    end
  end

  describe '#check_cfb' do
    it 'does not leave casting_cfb set (necro_casting? stays false) when Call from Beyond is disabled' do
      DRStats.guild = 'Necromancer'
      allow(DRCA).to receive(:prepare?)

      instance = build_spell_process(
        necromancer_zombie: { 'Call from Beyond' => { 'abbrev' => 'cfb', 'name' => 'Call from Beyond', 'mana' => 5 } },
        disabled_spells: Set.new(['cfb'])
      )
      gs = GameState.allocate
      gs.casting = false
      gs.casting_cfb = false
      gs.prepare_cfb = true # a trigger fired, so check_cfb will try to cast it

      instance.send(:check_cfb, gs)

      expect(DRCA).not_to have_received(:prepare?) # central guard skipped it
      expect(gs.casting_cfb).to be false           # ...and cleared the flag check_cfb set
      expect(gs.necro_casting?).to be false # so loot/rituals/pets are NOT suppressed
    end
  end

  # With use_auto_mana on a symbiosis (or sorcery) spell, cast_spell nudges the
  # spell's UserVars.discerns 'more' count: down by one (not below 0) when the
  # cast fails, up by one when it learned too little. prepare_spell's
  # check_discern wrote the entry, but the cast resolves seconds later, and by
  # then `;discern reset` (discern.lic: UserVars.discerns = {}) may have run on
  # its own thread, or check_discern may have stored an entry without 'more'
  # (a symbiosis discern that drew no recognised reply stores none).
  describe '#cast_spell auto-mana bookkeeping (UserVars.discerns more)' do
    def auto_mana_spell_process
      # symbiosis_learning_threshold: 2 is the profiles/base.yaml default.
      # combat_trainer_magic_gain_check: 0 keeps blacklist_spells (it has its
      # own nil hazard after a buff cast) out of these examples.
      settings = OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} },
                                symbiosis_learning_threshold: 2, combat_trainer_magic_gain_check: 0)
      instance = SpellProcess.new(settings, double('EquipmentManager'))
      # What prepare_spell leaves behind for a symbiosis Ease Burden cast.
      instance.instance_variable_set(:@symbiosis, true)
      instance.instance_variable_set(:@use_auto_mana, true)
      instance.instance_variable_set(:@abbrev, 'ease')
      instance.instance_variable_set(:@skill, 'Augmentation')
      instance.instance_variable_set(:@prepared_spell, { 'abbrev' => 'ease' })
      instance
    end

    def offense_allowed_game_state
      gs = GameState.allocate
      allow(gs).to receive(:is_offense_allowed?).and_return(true)
      gs
    end

    before(:each) do
      allow(DRC).to receive(:message)
      allow(DRStats).to receive(:trader?).and_return(false)
      allow(DRSkill).to receive(:getxp).and_return(10) # no learning between snapshot and check
    end

    it 'survives a failed cast after ;discern reset emptied UserVars.discerns, and does not re-create the entry' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = auto_mana_spell_process
      UserVars.discerns = {} # ;discern reset ran while the spell was preparing

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns).to eq({})
      expect(DRC).to have_received(:message).with('Casting spell ease failed - will no longer automatically increase')
    end

    it 'survives a cast that learned too little after ;discern reset, and does not re-create the entry' do
      allow(DRCA).to receive(:cast?).and_return(true)
      instance = auto_mana_spell_process
      UserVars.discerns = {}

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns).to eq({})
    end

    it 'survives a failed cast when UserVars.discerns is not set at all' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = auto_mana_spell_process
      UserVars.discerns = nil

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns).to be_nil
    end

    it 'counts a missing more as 0 on a failed cast: stores 0, not -1' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'mana' => 1, 'cambrinth' => nil } }

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns['ease']).to eq({ 'mana' => 1, 'cambrinth' => nil, 'more' => 0 })
    end

    it 'counts a missing more as 0 on a cast that learned too little: stores 1' do
      allow(DRCA).to receive(:cast?).and_return(true)
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'mana' => 1, 'cambrinth' => nil } }

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns['ease']['more']).to eq(1)
    end

    it 'counts a non-numeric more as 0 on a cast that learned too little: stores 1' do
      allow(DRCA).to receive(:cast?).and_return(true)
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'mana' => 1, 'more' => 'lots' } }

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns['ease']['more']).to eq(1)
    end

    it 'lowers more by one on a failed cast (2 -> 1) and marks the spell failed' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = auto_mana_spell_process
      prepared_spell = instance.instance_variable_get(:@prepared_spell) # cast_spell clears the ivar, not the hash
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(1)
      expect(prepared_spell['failed']).to be(true)
    end

    it 'keeps more at 0 on a failed cast (never negative)' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 0 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(0)
    end

    it 'raises more by one when the cast learned less than the threshold (2 -> 3)' do
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRSkill).to receive(:getxp).and_return(10, 11) # +1, one short of the threshold of 2
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(3)
    end

    it 'leaves more alone when the cast learned enough' do
      allow(DRCA).to receive(:cast?).and_return(true)
      allow(DRSkill).to receive(:getxp).and_return(10, 12) # +2, exactly the threshold of 2
      instance = auto_mana_spell_process
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(2)
    end

    it 'leaves more alone on a later good cast once this spell has failed' do
      allow(DRCA).to receive(:cast?).and_return(true)
      instance = auto_mana_spell_process
      instance.instance_variable_set(:@prepared_spell, { 'abbrev' => 'ease', 'failed' => true })
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(2)
    end

    # The other half of the auto-mana guard: a sorcery spell (spell_is_sorcery?:
    # its mana_type is not the caster's native mana) is adjusted without
    # symbiosis.
    def sorcery_spell_process
      instance = auto_mana_spell_process
      instance.instance_variable_set(:@symbiosis, nil)
      instance.instance_variable_set(:@prepared_spell, { 'abbrev' => 'ease', 'mana_type' => 'holy' })
      allow(DRStats).to receive(:native_mana).and_return('lunar')
      instance
    end

    it 'lowers more by one on a failed sorcery cast without symbiosis (2 -> 1)' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = sorcery_spell_process
      UserVars.discerns = { 'ease' => { 'min' => 5, 'more' => 2 } }

      instance.send(:cast_spell, offense_allowed_game_state)

      expect(UserVars.discerns['ease']['more']).to eq(1)
      expect(DRC).to have_received(:message).with('Casting spell ease failed - will no longer automatically increase')
    end

    it 'survives a failed sorcery cast without symbiosis after ;discern reset, and does not re-create the entry' do
      allow(DRCA).to receive(:cast?).and_return(false)
      instance = sorcery_spell_process
      UserVars.discerns = {}

      expect { instance.send(:cast_spell, offense_allowed_game_state) }.not_to raise_error

      expect(UserVars.discerns).to eq({})
      expect(DRC).to have_received(:message).with('Casting spell ease failed - will no longer automatically increase')
    end
  end
end

# ===========================================================================
# SpellProcess running the cast pipeline
#
# A spell passes through several ticks of SpellProcess#execute: one prepares
# it (check_offensive, check_training or a buff check calls prepare_spell),
# the ones after wait in check_current for the cambrinth to be charged and the
# pattern to be ready (ready_to_cast?), and the last one casts it
# (cast_spell). The tick that prepares it ends in check_current too, so it
# already charges the first cambrinth charge, and with prep_time 0 it casts.
# These examples drive a real SpellProcess, built by its own initialize,
# through those ticks against a real GameState, and pin what goes to the game
# on each one.
# ===========================================================================
RSpec.describe SpellProcess, 'running the cast pipeline' do
  include GameLineFeed

  # Game commands in the order they are sent: DRC.bput and fput commands, and
  # the cast DRCA.cast? sends ('cast' when the spell has no cast command of
  # its own, as lich-5 sends it). Cambrinth handling is logged by what it does.
  let(:sent) { [] }

  before(:each) do
    ct_setup
    DRStats.mana = 100
    allow(DRC).to receive(:message)
    allow(DRC).to receive(:bput) { |command, *_| sent << command and 'You let your concentration lapse' }
    allow(DRCA).to receive(:prepare?).and_return('You feel fully prepared to cast your spell.')
    allow(DRCA).to receive(:cast?) { |command, *_| sent << (command || 'cast') and true }
    allow(DRCA).to receive(:find_cambrinth) { sent << 'find cambrinth' }
    allow(DRCA).to receive(:charge?) { |_cambrinth, mana| sent << "charge #{mana}" and true }
    allow(DRCA).to receive(:invoke) { |_cambrinth, _use, amount| sent << (amount ? "invoke #{amount}" : 'invoke') }
    allow(DRCA).to receive(:stow_cambrinth) { sent << 'stow cambrinth' }
    allow(DRCA).to receive(:harness_mana) { |mana| sent << "harness #{mana.join(' ')}" }
    allow(DRCA).to receive(:check_to_harness).and_return(false)
  end

  # A SpellProcess built by its own initialize from these settings. Mana
  # thresholds are 0 and the no-gain check is off unless an example sets them.
  def spell_process(**settings)
    defaults = { buff_spells: {}, offensive_spells: [], offensive_spell_cycle: [], waggle_sets: { 'regalia' => {} },
                 gear_sets: { 'standard' => [] }, avtalia_array: [], offensive_spell_mana_threshold: 0,
                 training_spell_mana_threshold: 0, buff_spell_mana_threshold: 0, combat_trainer_magic_gain_check: 0 }
    process = SpellProcess.new(OpenStruct.new(defaults.merge(settings)), double('EquipmentManager'))
    allow(process).to receive(:fput) { |command| sent << command }
    allow(process).to receive(:pause)
    process
  end

  # A GameState in the middle of a hunt: a moth in the room, offense allowed,
  # no clean-up under way, nothing being cast, training Small Edged.
  def hunting_game_state(npcs: ['moth'])
    game_state = GameState.allocate
    game_state.instance_variable_set(:@clean_up_step, nil)
    game_state.instance_variable_set(:@action_count, 0)
    game_state.instance_variable_set(:@current_weapon_skill, 'Small Edged')
    game_state.casting = false
    allow(game_state).to receive(:npcs).and_return(npcs)
    allow(game_state).to receive(:is_offense_allowed?).and_return(true)
    allow(game_state).to receive(:sort_by_rate_then_rank) { |skills| skills }
    game_state
  end

  # Siphon Vitality as data/base-spells.yaml has it, prepared at 66 mana.
  def siphon_vitality(**extra)
    { 'name' => 'Siphon Vitality', 'abbrev' => 'SV', 'skill' => 'Targeted Magic', 'mana' => 66, 'prep' => 'target' }
      .merge(extra.transform_keys(&:to_s))
  end

  # Lethargy, a Debilitation spell.
  def lethargy(**extra)
    { 'name' => 'Lethargy', 'abbrev' => 'LETH', 'skill' => 'Debilitation', 'mana' => 10 }.merge(extra.transform_keys(&:to_s))
  end

  # Fire Shards, a Warrior Mage target spell, set up for Elemental Barrage.
  def fire_shards(**extra)
    { 'name' => 'Fire Shards', 'abbrev' => 'FS', 'skill' => 'Targeted Magic', 'mana' => 5, 'prep' => 'target', 'barrage' => true }
      .merge(extra.transform_keys(&:to_s))
  end

  # The tick that prepares, then the pattern forms, then the tick that casts.
  def prepare_then_cast(process, game_state)
    process.execute(game_state)
    Flags['ct-spellcast'] = true
    process.execute(game_state)
  end

  describe '#execute during the clean-up and the osrel mana wait' do
    it 'returns true without casting the prepared spell while the clean-up is stowing' do
      process = spell_process
      game_state = hunting_game_state
      process.send(:prepare_spell, siphon_vitality, game_state)
      Flags['ct-spellcast'] = true
      game_state.instance_variable_set(:@clean_up_step, 'stow')

      result = process.execute(game_state)

      expect(result).to be(true)
      expect(sent).to eq([])
      expect(game_state.casting).to be(true)
    end

    it 'returns false without casting the prepared spell while the clean-up dismisses the pet' do
      process = spell_process
      game_state = hunting_game_state
      process.send(:prepare_spell, siphon_vitality, game_state)
      Flags['ct-spellcast'] = true
      game_state.instance_variable_set(:@clean_up_step, 'dismiss_pet')

      result = process.execute(game_state)

      expect(result).to be(false)
      expect(sent).to eq([])
      expect(game_state.casting).to be(true)
    end

    it 'prepares nothing while Osrel Meraud waits for mana, and says so' do
      DRStats.mana = 30
      DRSpells._set_active_spells({ 'Osrel Meraud' => 80 })
      process = spell_process(offensive_spells: [siphon_vitality], osrel_amount: 10, osrel_mana_threshold: 50)
      game_state = hunting_game_state

      result = process.execute(game_state)

      expect(result).to be(false)
      expect(DRCA).not_to have_received(:prepare?)
      expect(DRC).to have_received(:message).with('Setting @osrel_need_mana to true until mana over 50. Current mana: 30')
      expect(DRC).to have_received(:message).with('Skipping other spell processes until @osrel_need_mana is false')
    end

    it 'runs no buff check while a spell is prepared, so a held Ignite is released only after the cast' do
      DRSpells._set_active_spells({ 'Ignite' => 10 })
      process = spell_process(buff_spells: { 'Ignite' => { 'abbrev' => 'ignite', 'recast' => 2 } })
      game_state = hunting_game_state
      allow(game_state).to receive(:weapon_name).and_return('scimitar')
      process.send(:prepare_spell, lethargy, game_state)

      process.execute(game_state)
      expect(sent).to eq([])

      Flags['ct-spellcast'] = true
      process.execute(game_state)
      process.execute(game_state)
      expect(sent).to eq(['cast', 'release ignite'])
    end

    it 'prepares and casts a spell with prep_time 0 in the same tick' do
      process = spell_process(offensive_spells: [siphon_vitality(prep_time: 0)])
      game_state = hunting_game_state

      process.execute(game_state)

      expect(DRCA).to have_received(:prepare?).with('SV', 66, nil, 'target', nil, nil, nil, nil)
      expect(sent).to eq(['cast'])
      expect(game_state.casting).to be(false)
    end
  end

  describe '#execute after a creature died' do
    it 're-arms the expire flag of offensive spells that are neither cyclic nor heavy' do
      plain = lethargy(abbrev: 'LETH', expire: 'You feel lethargic')
      cyclic = lethargy(abbrev: 'CYC', expire: 'The cyclic pattern fades', cyclic: true)
      heavy = lethargy(abbrev: 'BTN', expire: 'The naga fades', heavy: true)
      process = spell_process(offensive_spells: [plain, cyclic, heavy])
      game_state = hunting_game_state
      %w[ct-LETH ct-CYC ct-BTN].each { |flag| Flags.reset(flag) }
      game_state.casting = true
      game_state.cast_timer = Time.now
      game_state.mob_died = true

      process.execute(game_state)

      expect(Flags['ct-LETH']).to be(true)
      expect(Flags['ct-CYC']).to be(false)
      expect(Flags['ct-BTN']).to be(false)
    end
  end

  describe '#execute waiting for the pattern (ready_to_cast?)' do
    it 'casts once prep_time seconds have passed since the prep, and not a second sooner' do
      clock = Time.at(1_800_000_000)
      allow(Time).to receive(:now) { clock }
      process = spell_process(offensive_spells: [siphon_vitality(prep_time: 5)])
      game_state = hunting_game_state
      process.execute(game_state)
      expect(sent).to eq([])

      clock += 4
      process.execute(game_state)
      expect(sent).to eq([])

      clock += 1
      process.execute(game_state)
      expect(sent).to eq(['cast'])
    end

    it 'waits for the pattern even when the previous spell left the pattern-formed flag set' do
      process = spell_process(offensive_spells: [siphon_vitality])
      game_state = hunting_game_state
      Flags['ct-spellcast'] = true

      process.execute(game_state)
      process.execute(game_state)

      expect(sent).to eq([])
      expect(game_state.casting).to be(true)
    end
  end

  describe '#execute charging, invoking and harnessing cambrinth' do
    it 'charges one cambrinth charge per tick from the prep on, then invokes and casts on the tick after the last one' do
      process = spell_process(offensive_spells: [siphon_vitality(cambrinth: [10, 5])])
      game_state = hunting_game_state

      process.execute(game_state)
      expect(sent).to eq(['find cambrinth', 'charge 5', 'stow cambrinth'])

      Flags['ct-spellcast'] = true
      sent.clear
      process.execute(game_state)
      expect(sent).to eq(['find cambrinth', 'charge 10', 'stow cambrinth'])

      sent.clear
      process.execute(game_state)
      expect(sent).to eq(['find cambrinth', 'invoke', 'stow cambrinth', 'cast'])
    end

    it 'invokes nothing for the next spell when that one uses no cambrinth' do
      process = spell_process
      game_state = hunting_game_state
      process.send(:prepare_spell, siphon_vitality(cambrinth: [10]), game_state)
      Flags['ct-spellcast'] = true
      3.times { process.execute(game_state) }
      sent.clear

      process.send(:prepare_spell, lethargy, game_state)
      Flags['ct-spellcast'] = true
      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'invokes the exact mana charged when cambrinth_invoke_exact_amount is set, and forgets the total' do
      process = spell_process(offensive_spells: [siphon_vitality(cambrinth: [10, 5])], cambrinth_invoke_exact_amount: true)
      game_state = hunting_game_state
      process.execute(game_state)
      Flags['ct-spellcast'] = true
      process.execute(game_state)
      sent.clear

      process.execute(game_state)

      expect(sent).to eq(['find cambrinth', 'invoke 15', 'stow cambrinth', 'cast'])
      expect(game_state.charges_total).to be_nil
    end

    it 'skips the exact invoke when nothing is left to invoke, and still casts' do
      process = spell_process(offensive_spells: [siphon_vitality(cambrinth: [10])], cambrinth_invoke_exact_amount: true)
      game_state = hunting_game_state
      process.execute(game_state)
      Flags['ct-spellcast'] = true
      # The mana charged came from elsewhere: GameState#avtalia_charge takes
      # what an Avtalia cambrinth supplies off the total.
      game_state.charges_total = 0
      sent.clear

      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'harnesses the cambrinth mana instead of charging it when check_to_harness says so' do
      allow(DRCA).to receive(:check_to_harness).and_return(true)
      process = spell_process(offensive_spells: [siphon_vitality(cambrinth: [10, 5])])
      game_state = hunting_game_state
      process.execute(game_state)
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['harness 10 5', 'cast'])
    end

    it 'charges and invokes the cambrinth for a prep that forces cambrinth, even when check_to_harness says harness' do
      allow(DRCA).to receive(:check_to_harness).and_return(true)
      process = spell_process
      game_state = hunting_game_state
      process.send(:prepare_spell, lethargy(cambrinth: [10]), game_state, true)
      Flags['ct-spellcast'] = true

      2.times { process.execute(game_state) }

      expect(sent).to eq(['find cambrinth', 'charge 10', 'stow cambrinth', 'find cambrinth', 'invoke', 'stow cambrinth', 'cast'])
    end

    it 'feeds a cyclic spell from an Avtalia cambrinth on every tick it waits, with the mana it was prepared at' do
      process = spell_process(offensive_spells: [lethargy(cyclic: true, mana: 15)])
      game_state = hunting_game_state
      allow(DRCA).to receive(:release_cyclics)
      allow(game_state).to receive(:avtalia_cyclic)

      2.times { process.execute(game_state) }

      expect(game_state).to have_received(:avtalia_cyclic).with(15).twice
    end
  end

  describe '#execute casting (cast_spell)' do
    it 'casts a harmless spell while offensive magic is not allowed' do
      process = spell_process(offensive_spells: [lethargy(harmless: true)])
      game_state = hunting_game_state
      allow(game_state).to receive(:is_offense_allowed?).and_return(false)

      prepare_then_cast(process, game_state)

      expect(sent).to eq(['cast'])
    end

    it 'drops a prepared spell that is not harmless once offensive magic is no longer allowed' do
      process = spell_process(offensive_spells: [lethargy])
      game_state = hunting_game_state
      process.execute(game_state)
      allow(game_state).to receive(:is_offense_allowed?).and_return(false)
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['release spell', 'release mana'])
      expect(DRC).to have_received(:message).with('Dropping spell: Offensive magic is not allowed right now...')
      expect(game_state.casting).to be(false)
    end

    context 'with a Warrior Mage barrage spell' do
      it 'casts it as a barrage with the melee attack verb when the pattern is a target pattern' do
        process = spell_process(offensive_spells: [fire_shards])
        game_state = hunting_game_state
        allow(game_state).to receive(:can_use_barrage_attack?).and_return(true)
        allow(game_state).to receive(:melee_attack_verb).and_return('attack')

        prepare_then_cast(process, game_state)

        expect(sent).to eq(['barrage attack'])
      end

      it 'casts it normally when it was not prepared as a target pattern' do
        process = spell_process(offensive_spells: [fire_shards(prep: 'prepare')])
        game_state = hunting_game_state
        allow(game_state).to receive(:can_use_barrage_attack?).and_return(true)
        allow(game_state).to receive(:melee_attack_verb).and_return('attack')

        prepare_then_cast(process, game_state)

        expect(sent).to eq(['cast'])
      end

      it 'casts it normally when a barrage cannot be used now' do
        process = spell_process(offensive_spells: [fire_shards])
        game_state = hunting_game_state
        allow(game_state).to receive(:can_use_barrage_attack?).and_return(false)

        prepare_then_cast(process, game_state)

        expect(sent).to eq(['cast'])
      end
    end

    it "passes the spell's symbiosis, before and after steps on to the cast" do
      before_steps = [{ 'message' => 'tap my orb', 'matches' => ['You tap'] }]
      after_steps = [{ 'message' => 'rub my orb', 'matches' => ['You rub'] }]
      process = spell_process(offensive_spells: [lethargy(symbiosis: true, before: before_steps, after: after_steps)])
      game_state = hunting_game_state

      prepare_then_cast(process, game_state)

      expect(DRCA).to have_received(:cast?).with(nil, true, before_steps, after_steps)
    end

    context "with a spell that has a 'command' for the guardian warrior it summons" do
      it 'sends the command at once when a warrior is already in the room' do
        DRRoom.npcs = ['warrior']
        process = spell_process(offensive_spells: [lethargy(command: 'guard me')])
        game_state = hunting_game_state

        prepare_then_cast(process, game_state)

        expect(sent).to eq(['cast', 'command guard me'])
        expect(process).not_to have_received(:pause)
      end

      it 'waits up to 21 half-second pauses for the warrior, then sends the command anyway' do
        DRRoom.npcs = []
        process = spell_process(offensive_spells: [lethargy(command: 'guard me')])
        game_state = hunting_game_state
        pauses = 0
        allow(process).to receive(:pause) do
          pauses += 1
          raise 'the wait never ends' if pauses > 100
        end

        prepare_then_cast(process, game_state)

        expect(process).to have_received(:pause).with(0.5).exactly(21).times
        expect(sent).to eq(['cast', 'command guard me'])
      end
    end

    it "consumes the spell's expire flag once it is cast" do
      process = spell_process(offensive_spells: [lethargy(expire: 'You feel lethargic')])
      game_state = hunting_game_state
      expect(Flags['ct-LETH']).to be(true)

      prepare_then_cast(process, game_state)

      expect(sent).to eq(['cast'])
      expect(Flags['ct-LETH']).to be(false)
    end

    it 'leaves the expire flag of a buff with the same abbrev alone when the spell cast has no expire' do
      manifest_force = { 'name' => 'Manifest Force', 'abbrev' => 'MAF', 'skill' => 'Warding', 'mana' => 5 }
      process = spell_process(buff_spells: { 'Manifest Force' => manifest_force.merge('expire' => 'Your manifest force fades') })
      game_state = hunting_game_state
      process.send(:prepare_spell, manifest_force, game_state)
      Flags['ct-spellcast'] = true
      Flags['ct-MAF'] = true

      process.execute(game_state)

      expect(sent).to eq(['cast'])
      expect(Flags['ct-MAF']).to be(true)
    end

    it 'lowers the auto-mana discern of a symbiosis spell whose cast failed, and says why' do
      allow(DRCA).to receive(:check_discern) { |data, *_| data.merge('mana' => 20) }
      allow(DRCA).to receive(:cast?).and_return(false)
      UserVars.discerns = { 'LETH' => { 'more' => 3 } }
      process = spell_process(offensive_spells: [lethargy(symbiosis: true, use_auto_mana: true)])
      game_state = hunting_game_state

      prepare_then_cast(process, game_state)

      expect(DRCA).to have_received(:prepare?).with('LETH', 20, true, 'prep', nil, nil, nil, nil)
      expect(UserVars.discerns['LETH']['more']).to eq(2)
      expect(DRC).to have_received(:message).with('Casting spell LETH failed - will no longer automatically increase')
    end
  end

  describe '#execute suppressing a skill whose cast_only_to_train spells gain nothing (blacklist_spells)' do
    before(:each) { DRSkill._set_xp('Targeted Magic', 10) }

    def no_gain_status
      '***STATUS*** Suppressing Targeted Magic due to cast_only_to_train spells within that skill not gaining mindstates.'
    end

    it 'keeps the skill through magic_gain_check casts without a gain, suppresses it on the next, and moves to another skill' do
      process = spell_process(offensive_spells: [siphon_vitality(cast_only_to_train: true), lethargy],
                              combat_trainer_magic_gain_check: 1)
      game_state = hunting_game_state

      prepare_then_cast(process, game_state)
      expect(DRC).not_to have_received(:message).with(no_gain_status)

      prepare_then_cast(process, game_state)
      expect(DRC).to have_received(:message).with(no_gain_status).once

      process.execute(game_state)
      expect(DRCA).to have_received(:prepare?).with('SV', any_args).twice
      expect(DRCA).to have_received(:prepare?).with('LETH', any_args).once
    end

    it 'starts the count again after a cast that gains' do
      process = spell_process(offensive_spells: [siphon_vitality(cast_only_to_train: true)], combat_trainer_magic_gain_check: 1)
      game_state = hunting_game_state

      prepare_then_cast(process, game_state)
      allow(DRCA).to receive(:cast?) { DRSkill._set_xp('Targeted Magic', 11) and true }
      prepare_then_cast(process, game_state)
      allow(DRCA).to receive(:cast?).and_return(true)
      prepare_then_cast(process, game_state)

      expect(DRC).not_to have_received(:message).with(no_gain_status)
    end

    it 'never counts a skill that is already at 34' do
      DRSkill._set_xp('Targeted Magic', 34)
      process = spell_process(offensive_spells: [siphon_vitality(cast_only_to_train: true)], combat_trainer_magic_gain_check: 1,
                              magic_exp_training_max_threshold: 34)
      game_state = hunting_game_state

      3.times { prepare_then_cast(process, game_state) }

      expect(DRC).not_to have_received(:message).with(no_gain_status)
      expect(DRCA).to have_received(:prepare?).with('SV', any_args).exactly(3).times
    end

    it 'counts every offensive spell when the cast_only_to_train setting is on, flagged or not' do
      process = spell_process(offensive_spells: [siphon_vitality], combat_trainer_magic_gain_check: 1, cast_only_to_train: true)
      game_state = hunting_game_state

      2.times { prepare_then_cast(process, game_state) }

      expect(DRC).to have_received(:message).with(no_gain_status)
    end

    it 'forgets the offensive spell once it is cast, so a later cast is not counted against it' do
      process = spell_process(offensive_spells: [siphon_vitality(cast_only_to_train: true)], combat_trainer_magic_gain_check: 1)
      game_state = hunting_game_state

      prepare_then_cast(process, game_state)

      expect(process.instance_variable_get(:@magic_last_spell)).to be_nil
      expect(process.instance_variable_get(:@magic_last_exp)).to eq(-1)
    end
  end

  describe '#prepare_spell' do
    {
      'the plain prep command'                      => [{}, 'prep'],
      "the spell's prep command"                    => [{ 'prep' => 'target' }, 'target'],
      "the spell's prep_type over its prep command" => [{ 'prep' => 'target', 'prep_type' => 'invoke' }, 'invoke']
    }.each do |name, (keys, command)|
      it "prepares with #{name}" do
        process = spell_process
        game_state = hunting_game_state

        process.send(:prepare_spell, lethargy.merge(keys), game_state)

        expect(DRCA).to have_received(:prepare?).with('LETH', 10, nil, command, nil, nil, nil, nil)
      end
    end

    context "with prep_type 'segue'" do
      it 'segues instead of preparing, and waits on no spell, when the segue works' do
        allow(DRCA).to receive(:segue?).and_return(true)
        process = spell_process
        game_state = hunting_game_state

        process.send(:prepare_spell, lethargy(prep_type: 'segue'), game_state)

        expect(DRCA).to have_received(:segue?).with('LETH', 10)
        expect(DRCA).not_to have_received(:prepare?)
        expect(game_state.casting).to be(false)
      end

      it 'prepares with the plain prep command when the segue does not work' do
        allow(DRCA).to receive(:segue?).and_return(false)
        process = spell_process
        game_state = hunting_game_state

        process.send(:prepare_spell, lethargy(prep_type: 'segue'), game_state)

        expect(DRCA).to have_received(:prepare?).with('LETH', 10, nil, 'prep', nil, nil, nil, nil)
        expect(game_state.casting).to be(true)
      end
    end

    context 'with recast_every' do
      it "starts the recast timer of every spell for the same pet_type, not just this one's" do
        process = spell_process
        zombie_spell = lethargy(abbrev: 'ZOMB', recast_every: 600, pet_type: 'zombie')
        other_zombie_spell = lethargy(abbrev: 'OTHER', recast_every: 600, pet_type: 'zombie')

        process.send(:prepare_spell, zombie_spell, hunting_game_state)

        expect(process.send(:check_spell_timer?, other_zombie_spell)).to be(false)
      end

      it "starts the spell's own recast timer when it has no pet_type" do
        process = spell_process
        spell = lethargy(recast_every: 600)

        process.send(:prepare_spell, spell, hunting_game_state)

        expect(process.send(:check_spell_timer?, spell)).to be(false)
      end
    end

    context 'with Moonblade while a moon weapon from Katamba is held' do
      before(:each) do
        allow(DRCMM).to receive(:hold_moon_weapon?).and_return(true)
        allow(DRCMM).to receive(:moon_used_to_summon_weapon).and_return('katamba')
        allow(DRCMM).to receive(:drop_moon_weapon?).and_return(true)
      end

      def moonblade = { 'name' => 'Moonblade', 'abbrev' => 'MOONBLADE', 'skill' => 'Utility', 'mana' => 5, 'moon' => true }

      it "refreshes the held weapon while Katamba's moon timer still reads 4" do
        UserVars.moons = { 'katamba' => { 'timer' => 4 }, 'visible' => ['katamba'] }
        process = spell_process
        game_state = hunting_game_state
        process.send(:prepare_spell, moonblade, game_state)
        Flags['ct-spellcast'] = true

        process.execute(game_state)

        expect(sent).to eq(['cast katamba refresh'])
        expect(DRCMM).not_to have_received(:drop_moon_weapon?)
      end

      it "drops the held weapon and summons a new one once Katamba's moon timer reads 3" do
        UserVars.moons = { 'katamba' => { 'timer' => 3 }, 'visible' => ['katamba'] }
        process = spell_process
        game_state = hunting_game_state
        process.send(:prepare_spell, moonblade, game_state)
        Flags['ct-spellcast'] = true

        process.execute(game_state)

        expect(DRCMM).to have_received(:drop_moon_weapon?)
        expect(sent).to eq(['cast katamba'])
      end
    end

    it 'marks a Regalia prep as casting regalia, and the next prep of another spell as not' do
      process = spell_process
      game_state = hunting_game_state

      process.send(:prepare_spell, lethargy(abbrev: 'REGAL', name: 'Regalia'), game_state)
      expect(game_state.casting_regalia).to be(true)

      process.send(:prepare_spell, lethargy, game_state)
      expect(game_state.casting_regalia).to be(false)
    end

    {
      'a Targeted Magic spell'                => [{ 'prep' => 'prepare' }, 1],
      'a target-pattern spell of other magic' => [{ 'skill' => 'Debilitation' }, 1],
      'a spell of other magic'                => [{ 'skill' => 'Debilitation', 'prep' => 'prepare' }, 0]
    }.each do |name, (keys, actions)|
      it "counts #{actions} attack action(s) for preparing #{name} while training Targeted Magic" do
        process = spell_process
        game_state = hunting_game_state
        game_state.instance_variable_set(:@current_weapon_skill, 'Targeted Magic')

        process.send(:prepare_spell, siphon_vitality.merge(keys), game_state)

        expect(game_state.action_count).to eq(actions)
      end
    end

    it 'counts no attack action for a Targeted Magic spell while training a weapon' do
      process = spell_process
      game_state = hunting_game_state

      process.send(:prepare_spell, siphon_vitality, game_state)

      expect(game_state.action_count).to eq(0)
    end
  end

  # reset_casting_state is how every abandoned spell is forgotten: a failed or
  # skipped prep, the spell-loss lines, the 70 s check_timer recovery.
  describe '#execute abandoning a spell on the loss line' do
    it 'clears every piece of casting state the abandoned spell left' do
      process = spell_process
      game_state = hunting_game_state
      game_state.cast_timer = Time.now
      %i[casting hide_on_cast casting_weapon_buff casting_consume casting_nr casting_cfb casting_cfw
         casting_cyclic casting_sorcery casting_moonblade casting_regalia].each { |flag| game_state.send(:"#{flag}=", true) }
      { custom_cast: 'cast my sword', symbiosis: true, barrage: true, before: [{}], after: [{}], skill: 'Targeted Magic',
        abbrev: 'SV', use_auto_mana: true, prepared_spell: siphon_vitality, should_invoke: [10], should_harness: true }
        .each { |name, value| process.instance_variable_set(:"@#{name}", value) }
      deliver('<spell>None</spell>Your pattern dissipates with the loss of your target.')

      process.execute(game_state)

      game_state_flags = %i[casting cast_timer hide_on_cast casting_weapon_buff casting_consume casting_nr casting_cfb
                            casting_cfw casting_cyclic casting_sorcery casting_moonblade casting_regalia]
                         .to_h { |flag| [flag, game_state.send(flag)] }
      expect(game_state_flags).to eq(
        casting: false, cast_timer: nil, hide_on_cast: false, casting_weapon_buff: false, casting_consume: false,
        casting_nr: false, casting_cfb: false, casting_cfw: false, casting_cyclic: false, casting_sorcery: false,
        casting_moonblade: false, casting_regalia: false
      )
      spell_state = %i[custom_cast symbiosis barrage before after skill abbrev use_auto_mana prepared_spell should_invoke should_harness]
                    .to_h { |name| [name, process.instance_variable_get(:"@#{name}")] }
      expect(spell_state).to eq(
        custom_cast: nil, symbiosis: nil, barrage: nil, before: nil, after: nil, skill: nil, abbrev: nil,
        use_auto_mana: nil, prepared_spell: nil, should_invoke: nil, should_harness: false
      )
    end
  end

  # check_offensive and check_training clear both spell-loss flags after they
  # prepare a spell, so a loss line that arrives while the new spell is being
  # prepared does not make the next tick abandon it. The lines are the ones
  # the spell-pattern-gone examples further down use, the target-dead line as
  # Saelia's log has it (2026-12-10).
  describe '#execute when a spell-loss line arrives during the prep' do
    loss_lines = {
      'the loss line'        => '<spell>None</spell>Your pattern dissipates with the loss of your target.',
      'the target-dead line' => 'Your target pattern dissipates because <pushBold/>the void-black moth<popBold/> is dead, ' \
                                'but the main spell remains intact.'
    }

    def prepare_while_game_sends(line)
      allow(DRCA).to receive(:prepare?) do
        deliver(line)
        'You feel fully prepared to cast your spell.'
      end
    end

    loss_lines.each do |name, line|
      it "keeps an offensive spell prepared on the tick after #{name} came during its prep" do
        process = spell_process(offensive_spells: [siphon_vitality])
        game_state = hunting_game_state
        prepare_while_game_sends(line)

        process.execute(game_state)
        process.execute(game_state)

        expect(game_state.casting).to be(true)
        expect(DRCA).to have_received(:prepare?).once
      end

      it "keeps a training spell prepared on the tick after #{name} came during its prep" do
        ward = { 'name' => 'Manifest Force', 'abbrev' => 'MAF', 'skill' => 'Warding', 'mana' => 5, 'harmless' => true }
        process = spell_process(combat_spell_training: { 'Warding' => ward }, combat_spell_timer: 45)
        process.instance_variable_set(:@training_cast_timer, Time.now - 1) # the first training cast waits 45 s after start
        game_state = hunting_game_state(npcs: [])
        prepare_while_game_sends(line)

        process.execute(game_state)
        process.execute(game_state)

        expect(game_state.casting).to be(true)
        expect(DRCA).to have_received(:prepare?).once
      end
    end
  end
end

# ===========================================================================
# Spell and ability Flags -- only the game's own line sets them
#
# Lich tests every Flags matcher against every server line, including other
# players' speech, whispers and ESP. These flags make combat-trainer recast,
# disable or drop spells, so each must match only the game's line. The
# matchers under test are the ones the real initializers/setup register.
# ===========================================================================
RSpec.describe 'Spell and ability flags match only the game line' do
  before(:each) { ct_setup }

  include GameLineFeed

  # The same text as another player's ESP, speech or whisper, plain and as raw XML.
  def player_shapes(text)
    {
      'ESP'         => %([General][Mallory] "#{text}"),
      'raw ESP'     => %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
      'say'         => %(Mallory says, "#{text}"),
      'raw say'     => %(<preset id='speech'>Mallory says</preset>, "#{text}"),
      'whisper'     => %(Mallory whispers, "#{text}"),
      'raw whisper' => %(<preset id='speech'>Mallory whispers</preset>, "#{text}")
    }
  end

  def fires?(key, line)
    Flags.reset(key)
    deliver(line)
    Flags[key] ? true : false
  end

  # Asserts the flag fires on the game line (bare, behind leading tags, and behind
  # the spell status element the game puts before some lines, in both its shapes:
  # '<spell>None</spell>' and '<spell exist='spell'>Gauge Flow</spell>') and on
  # none of the player shapes of the same text, even when that element comes first.
  def expect_game_line_only(key, game_line)
    expect(fires?(key, game_line)).to be(true), "#{key} missed the game line"
    expect(fires?(key, "<pushBold/>#{game_line}")).to be(true), "#{key} missed the game line behind a tag"
    ['<spell>None</spell>', "<spell exist='spell'>Gauge Flow</spell>"].each do |status|
      expect(fires?(key, "#{status}#{game_line}")).to be(true), "#{key} missed the game line behind #{status}"
    end
    player_shapes(game_line).each do |shape, line|
      expect(fires?(key, line)).to be(false), "#{key} fired on #{shape}: #{line}"
      ['<spell>None</spell>', "<spell exist='spell'>Gauge Flow</spell>"].each do |status|
        expect(fires?(key, "#{status}#{line}")).to be(false), "#{key} fired on #{shape} behind #{status}: #{line}"
      end
    end
  end

  def registered_spell_process(buff_spells: {}, offensive_spells: [])
    settings = OpenStruct.new(buff_spells: buff_spells, offensive_spells: offensive_spells,
                              waggle_sets: { 'regalia' => {} }, gear_sets: { 'standard' => [] }, avtalia_array: [])
    SpellProcess.new(settings, double('EquipmentManager'))
  end

  describe 'CTGameLine.matcher' do
    it 'keeps a message that follows a creature name, even behind a tag with quoted attributes' do
      line = '<pushStream id="combat" />The swirling confines of malevolent darkness wane from about a jeol moradu.'
      expect(line).to match(/#{CTGameLine.matcher('malevolent darkness wane')}/i)
    end

    it "treats a leading '^' as line start, so the message cannot follow other text" do
      matcher = /#{CTGameLine.matcher('^Your rage dissipates')}/i
      expect('<pushBold/>Your rage dissipates, pulling you away.').to match(matcher)
      expect('The goblin sneers. Your rage dissipates.').not_to match(matcher)
    end

    it 'groups the message, so an alternation in data stays behind the anchor' do
      matcher = /#{CTGameLine.matcher('first message|second message')}/i
      expect('The goblin flees. second message').to match(matcher)
      expect('Mallory says, "second message"').not_to match(matcher)
    end
  end

  describe 'SpellProcess when the game says the spell pattern is gone' do
    # A real SpellProcess mid-cast: a stealthy sorcery spell that was charging
    # cambrinth and is tracked for the no-gain check. Returns [process, game_state].
    def mid_cast
      DRStats.mana = 100
      settings = OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} },
                                gear_sets: { 'standard' => [] }, avtalia_array: [], buff_spell_mana_threshold: 40,
                                offensive_spell_mana_threshold: 40, training_spell_mana_threshold: 50)
      instance = SpellProcess.new(settings, double('EquipmentManager'))
      instance.instance_variable_set(:@should_invoke, [10, 10])
      instance.instance_variable_set(:@magic_last_spell, { 'abbrev' => 'fire', 'skill' => 'Targeted Magic' })
      instance.instance_variable_set(:@magic_last_exp, 12)
      game_state = GameState.allocate
      game_state.instance_variable_set(:@clean_up_step, nil)
      game_state.casting = true
      game_state.cast_timer = Time.now
      game_state.casting_sorcery = true
      game_state.hide_on_cast = true
      [instance, game_state]
    end

    def casting_state(instance, game_state)
      {
        casting: game_state.casting, cast_timer: game_state.cast_timer, casting_sorcery: game_state.casting_sorcery,
        hide_on_cast: game_state.hide_on_cast, should_invoke: instance.instance_variable_get(:@should_invoke),
        magic_last_spell: instance.instance_variable_get(:@magic_last_spell),
        magic_last_exp: instance.instance_variable_get(:@magic_last_exp)
      }
    end

    # The target-dead line leaves the main spell prepared on the game side, but
    # combat-trainer stops waiting on it and prepares the next spell, so none of
    # the abandoned spell's state may carry into that next spell either. It is
    # given here the way Flags see it: links removed, the bold kept (Saelia's
    # log, 2026-12-10 07:39:19).
    {
      'the loss line (with its spell status element)' => ['ct-spelllost', '<spell>None</spell>Your pattern dissipates with the loss of your target.'],
      'the concentration-lapse line'                  => ['ct-spelllost', 'Your concentration lapses and you lose your targeting pattern.'],
      'the target-dead line'                          => ['ct-spell-target-dead', 'Your target pattern dissipates because <pushBold/>the void-black moth<popBold/> is dead, but the main spell remains intact.']
    }.each do |name, (flag, game_line)|
      it "clears all of the abandoned spell's casting state on #{name}" do
        instance, game_state = mid_cast
        deliver(game_line)

        instance.execute(game_state)

        expect(casting_state(instance, game_state)).to eq(
          casting: false, cast_timer: nil, casting_sorcery: false, hide_on_cast: false,
          should_invoke: nil, magic_last_spell: nil, magic_last_exp: -1
        )
      end

      # A buff prepared after the reset comes through a path that does not reset
      # the flag itself, so execute must consume the flag on the first tick or
      # every later tick would wipe the new spell before it can be cast.
      it "clears the state once per #{name}, leaving a spell prepared afterwards alone" do
        instance, game_state = mid_cast
        deliver(game_line)
        instance.execute(game_state)
        expect(Flags[flag]).to be_falsey

        game_state.casting = true
        game_state.cast_timer = Time.now
        instance.instance_variable_set(:@prepared_spell, { 'abbrev' => 'ease' })
        instance.instance_variable_set(:@should_invoke, [5])
        instance.execute(game_state)

        expect(game_state.casting).to be true
        expect(game_state.cast_timer).not_to be_nil
        expect(instance.instance_variable_get(:@prepared_spell)).to eq('abbrev' => 'ease')
        expect(instance.instance_variable_get(:@should_invoke)).to eq([5])
      end
    end
  end

  # A target spell's pattern sits on one creature. The game names it by its
  # exist id when the pattern starts ("You begin to weave mana lines into a
  # target pattern around <a exist=...>") and again when it has formed. Flags
  # only see those lines with the links removed, so the id is read from the raw
  # line. When that creature has died, a cast only draws "Your target pattern
  # dissipates because the ... is dead, but the main spell remains intact",
  # and lich-5's cast? then releases the spell anyway: Saelia and Cithrin sent
  # 97 such casts in four days (2026-12-08 to 12-11). Real lines: Cithrin's
  # log 2026-12-11 17:10:42 (target SV 66 at moth 45813252) and the pattern
  # lines logged for Saelia and Cithrin in the same days.
  describe 'SpellProcess casting a target spell whose creature has died' do
    moth_pattern_started = 'You begin to weave mana lines into a target pattern around ' \
                           '<pushBold/>a <a exist="45813252" noun="moth">void-black umbral moth</a><popBold/>.'
    moradu_pattern_formed = 'Your formation of a targeting pattern around ' \
                            '<pushBold/>a <a exist="35473865" noun="moradu">jeol moradu</a><popBold/> has completed.'

    let(:sent) { [] }

    before(:each) do
      @hooks_before = DownstreamHook.list
      allow(DRC).to receive(:bput) { |command, *_| sent << command and 'You let your concentration lapse' }
      allow(DRC).to receive(:message)
      allow(DRCA).to receive(:cast?) { |command, *_| sent << (command || 'cast') and true }
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRStats).to receive(:trader?).and_return(false)
    end

    after(:each) { (DownstreamHook.list - @hooks_before).each { |name| DownstreamHook.remove(name) } }

    # A real SpellProcess built by its own initialize, so whatever it registers
    # to read the game is the real thing. magic_gain_check 0 keeps the no-gain
    # blacklist out of these examples.
    def necromancer_spell_process
      settings = OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} },
                                gear_sets: { 'standard' => [] }, avtalia_array: [], combat_trainer_magic_gain_check: 0)
      SpellProcess.new(settings, double('EquipmentManager'))
    end

    def hunting_game_state
      game_state = GameState.allocate
      game_state.instance_variable_set(:@clean_up_step, nil)
      game_state.casting = false
      allow(game_state).to receive(:is_offense_allowed?).and_return(true)
      game_state
    end

    # Siphon Vitality as data/base-spells.yaml has it, prepared at 66 mana.
    def siphon_vitality
      { 'name' => 'Siphon Vitality', 'abbrev' => 'SV', 'skill' => 'Targeted Magic', 'mana' => 66, 'prep' => 'target', 'cambrinth' => [] }
    end

    include GameLineFeed

    # Prepares the spell through prepare_spell; the game's lines during the prep
    # arrive as raw XML, the way lich-5 hands them on (deliver).
    def prepare_while_game_sends(process, game_state, spell, *raw_lines)
      allow(DRCA).to receive(:prepare?) do
        raw_lines.each { |raw| deliver(raw) }
        'You begin to weave mana lines into a target pattern around'
      end
      process.send(:prepare_spell, spell, game_state)
    end

    def creatures(*list) = Lich::DragonRealms::Creature._set_room(list)

    def moth(dead:) = Lich::DragonRealms::CreatureInstance.new(45_813_252, 'moth', 'void-black umbral moth', dead: dead)

    it 'releases the spell instead of casting at a pattern whose creature is dead' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moth_pattern_started)
      creatures(moth(dead: true))
      Flags['ct-spellcast'] = true # the pattern has formed

      process.execute(game_state)

      expect(sent).to eq(['release spell', 'release mana'])
      expect(game_state.casting).to be false
      expect(DRC).to have_received(:message).with('Dropping spell SV: the creature its target pattern is on is dead.')
    end

    it 'does not count the dropped spell for the no-gain check, since it was never cast' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moth_pattern_started)
      process.instance_variable_set(:@magic_last_spell, siphon_vitality)
      process.instance_variable_set(:@magic_last_exp, 10)
      creatures(moth(dead: true))

      process.execute(game_state)

      expect(process.instance_variable_get(:@magic_last_spell)).to be_nil
      expect(process.instance_variable_get(:@magic_last_exp)).to eq(-1)
    end

    it 'releases a symbiosis prepared with the spell too' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality.merge('symbiosis' => true), moth_pattern_started)
      creatures(moth(dead: true))

      process.execute(game_state)

      expect(sent).to eq(['release spell', 'release mana', 'release symb'])
    end

    it 'drops the spell as soon as the creature is dead, without waiting out the prep' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality.merge('prep_time' => 30), moth_pattern_started)
      creatures(moth(dead: true))

      process.execute(game_state)

      expect(sent).to eq(['release spell', 'release mana'])
      expect(game_state.casting).to be false
    end

    it 'casts as before when the pattern creature is alive' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moth_pattern_started)
      creatures(moth(dead: false))
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'casts as before when the creature registry does not know the pattern creature' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moth_pattern_started)
      creatures
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'reads the creature from the pattern-formed line as well' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moradu_pattern_formed)
      creatures(Lich::DragonRealms::CreatureInstance.new(35_473_865, 'moradu', 'jeol moradu', dead: true))

      process.execute(game_state)

      expect(sent).to eq(['release spell', 'release mana'])
    end

    it 'leaves the next spell alone when the creature of the dropped one is still lying dead' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      prepare_while_game_sends(process, game_state, siphon_vitality, moth_pattern_started)
      creatures(moth(dead: true))
      process.execute(game_state)
      sent.clear

      area_spell = siphon_vitality.merge('name' => 'Area Spell', 'abbrev' => 'AREA')
      prepare_while_game_sends(process, game_state, area_spell, 'Your target pattern has finished forming around the area.')
      Flags['ct-spellcast'] = true
      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'does not take a creature named in a quoted line for the pattern creature' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      speech = '<a exist="-10609750" noun="Qizhan">Qizhan</a> says, "Your formation of a targeting pattern around ' \
               '<a exist="45813252" noun="moth">void-black umbral moth</a> has completed."'
      prepare_while_game_sends(process, game_state, siphon_vitality, speech)
      creatures(moth(dead: true))
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'takes no creature from a pattern line that names it without a link, even when a later sentence links something' do
      process = necromancer_spell_process
      game_state = hunting_game_state
      unlinked = 'You begin to weave mana lines into a target pattern around a void-black umbral moth.  ' \
                 'You also see <a exist="45813252" noun="moth">void-black umbral moth</a>.'
      prepare_while_game_sends(process, game_state, siphon_vitality, unlinked)
      creatures(moth(dead: true))
      Flags['ct-spellcast'] = true

      process.execute(game_state)

      expect(sent).to eq(['cast'])
    end

    it 'passes every line on unchanged' do
      necromancer_spell_process

      expect(DownstreamHook.run(moth_pattern_started)).to eq(moth_pattern_started)
    end

    it 'scopes its hook to the script, so Lich removes it if the script dies' do
      necromancer_spell_process

      expect(DownstreamHook._hook_persist['combat-trainer-pattern-target']).to be(false)
    end
  end

  describe 'SpellProcess flags' do
    {
      'ct-spelllost'     => 'Your concentration lapses and you lose your targeting pattern.',
      'ct-need-bless'    => 'Your sword passes through the ghost with no effect.',
      'ct-shock-warning' => 'You are distinctly aware that completion of this spell pattern may bring you shock.',
      'ct-spell-unknown' => 'You have no idea how to cast that spell.'
    }.each do |key, game_line|
      it "#{key} fires on the game line only" do
        registered_spell_process
        expect_game_line_only(key, game_line)
      end
    end

    # The empath safety gate. While a spell is prepared the game sends the spell
    # status element with an attribute and the spell's name, as in
    # "<spell exist='spell'>Gauge Flow</spell>Since you're not feeding...".
    it 'ct-shock-warning fires on the warning behind the spell status that names the prepared spell' do
      registered_spell_process

      expect(fires?('ct-shock-warning', "<spell exist='spell'>Heal</spell>You are distinctly aware that completion of this spell pattern may bring you shock.")).to be true
    end

    # The loss line as the game sends it: 195 of 195 logged loss lines start with
    # the spell status element, because losing the pattern empties the prepared spell.
    it 'ct-spelllost fires on the real loss line, which starts with the spell status element' do
      registered_spell_process

      expect(fires?('ct-spelllost', '<spell>None</spell>Your pattern dissipates with the loss of your target.')).to be true
    end

    it 'ct-spelllost fires on the loss line only from the game' do
      registered_spell_process

      expect_game_line_only('ct-spelllost', 'Your pattern dissipates with the loss of your target.')
    end

    # The game's reply to a cast whose target pattern sits on a creature that
    # has died: 97 of them in four days (Saelia on void-black moths, Cithrin on
    # jeol moradu, 2026-12-08 to 12-11), the creature's name in bold.
    {
      'a void-black moth' => 'Your target pattern dissipates because <pushBold/>the void-black moth<popBold/> is dead, but the main spell remains intact.',
      'a jeol moradu'     => 'Your target pattern dissipates because <pushBold/>the jeol moradu<popBold/> is dead, but the main spell remains intact.'
    }.each do |creature, game_line|
      it "ct-spell-target-dead fires on the real target-dead line for #{creature}, and ct-spelllost stays clear" do
        registered_spell_process

        expect(fires?('ct-spell-target-dead', game_line)).to be true
        expect(fires?('ct-spelllost', game_line)).to be false
      end
    end

    it 'ct-spell-target-dead fires on the target-dead line only from the game' do
      registered_spell_process

      expect_game_line_only('ct-spell-target-dead', 'Your target pattern dissipates because the jeol moradu is dead, but the main spell remains intact.')
    end

    it 'ct-spell-target-dead still fires on the older wording it has always matched' do
      registered_spell_process

      expect(fires?('ct-spell-target-dead', 'Your secondary spell pattern dissipates because your target is dead, but the main spell remains intact.')).to be true
    end

    context 'as a Trader' do
      before { DRStats.guild = 'Trader' }

      {
        'ct-starlight-depleted' => 'You do not have enough starlight to cast that.',
        'ct-regalia-expired'    => 'Your crystalline regalia glimmers weakly.',
        'ct-regalia-succeeded'  => 'You cup your palms skyward to bask in the starlight.'
      }.each do |key, game_line|
        it "#{key} fires on the game line only" do
          registered_spell_process
          expect_game_line_only(key, game_line)
        end
      end

      it 'keeps the starlight spells when another player talks about starlight' do
        buffs = { 'Blur' => { 'abbrev' => 'blur', 'starlight_threshold' => 0 } }
        instance = registered_spell_process(buff_spells: buffs)
        game_state = instance_double(GameState, casting_regalia: false)
        allow(game_state).to receive(:regalia_cancel=)
        allow(DRC).to receive(:message)
        player_shapes('I do not have enough starlight').each_value do |line|
          deliver(line)
          instance.send(:check_trader_magic, game_state)
        end
        expect(instance.instance_variable_get(:@buff_spells).keys).to eq(['Blur'])
        expect(game_state).not_to have_received(:regalia_cancel=)
      end

      it 'drops the starlight spells on the game line' do
        buffs = { 'Blur' => { 'abbrev' => 'blur', 'starlight_threshold' => 0 } }
        instance = registered_spell_process(buff_spells: buffs)
        game_state = instance_double(GameState, casting_regalia: false)
        allow(game_state).to receive(:regalia_cancel=)
        allow(DRC).to receive(:message)
        deliver('You do not have enough starlight to cast that.')
        instance.send(:check_trader_magic, game_state)
        expect(instance.instance_variable_get(:@buff_spells)).to be_empty
        expect(game_state).to have_received(:regalia_cancel=).with(true)
      end
    end

    describe 'unknown spell during preparation' do
      let(:data) { { 'abbrev' => 'EASE', 'name' => 'Ease Burden', 'mana' => 3 } }

      def prepare_hearing(line)
        instance = registered_spell_process
        game_state = GameState.allocate
        game_state.casting = false
        allow(DRC).to receive(:message)
        allow(DRCA).to receive(:prepare?) do
          deliver(line)
          false
        end
        instance.send(:prepare_spell, data, game_state)
        instance
      end

      it 'disables the spell when the game says it is unknown' do
        expect(prepare_hearing('You have no idea how to cast that spell.').send(:spell_disabled?, 'ease')).to be true
      end

      it 'keeps the spell when another player says the same thing' do
        player_shapes('You have no idea how to cast that spell.').each do |shape, line|
          expect(prepare_hearing(line).send(:spell_disabled?, 'ease')).to be(false), shape
        end
      end
    end

    describe 'spell expiry flags from spell data' do
      it 'fire on the expiry line, including one that follows a creature name' do
        offensive = [{ 'abbrev' => 'mb', 'expire' => 'A heavy earthen ballista loses its cohesion and crumples into a pile of debris.' },
                     { 'abbrev' => 'mal', 'expire' => 'malevolent darkness wane' }]
        registered_spell_process(offensive_spells: offensive)
        expect_game_line_only('ct-mb', 'A heavy earthen ballista loses its cohesion and crumples into a pile of debris.')
        expect_game_line_only('ct-mal', 'The swirling confines of malevolent darkness wane from about a jeol moradu.')
      end

      it 'start set, so the spell is cast once before any expiry line' do
        buffs = { 'Zephyr' => { 'abbrev' => 'zephyr', 'expire' => 'the breeze fades from the area' } }
        registered_spell_process(buff_spells: buffs)
        expect(Flags['ct-zephyr']).to be true
        expect_game_line_only('ct-zephyr', 'With a final gust, the breeze fades from the area.')
      end
    end
  end

  describe 'AbilityProcess flags' do
    let(:barb_abilities) do
      {
        'Python'   => { 'expired_message' => 'finish practicing the Form of the Python' },
        'Blizzard' => { 'expired_message' => '^Your blizzard of hate melts away, leaving you deflated' }
      }
    end

    def registered_ability_process(**settings)
      $test_data = OpenStruct.new(spells: OpenStruct.new(barb_abilities: barb_abilities))
      AbilityProcess.new(OpenStruct.new({ buff_nonspells: { 'barb_buffs' => %w[Python Blizzard] }, battle_cries: [] }.merge(settings)))
    end

    it 'barbarian buff expiry flags fire on the game line only, whether or not the data is anchored' do
      registered_ability_process
      expect_game_line_only('ap-Python-expired', 'You feel your inner fire cool as you finish practicing the Form of the Python.')
      expect_game_line_only('ap-Blizzard-expired', 'Your blizzard of hate melts away, leaving you deflated and empty of its violent rage.')
      expect(fires?('ap-Blizzard-expired', 'The goblin says nothing. Your blizzard of hate melts away, leaving you deflated.')).to be false
    end

    it 'glyph of mana expiry fires on the game line only' do
      registered_ability_process(paladin_use_mana_glyph: true)
      expect_game_line_only('glyph-mana-expired', 'You sense the holy power return to normal.')
    end
  end

  describe 'GameState barbarian ability flags' do
    it 'fire on the game line only' do
      DRStats.guild = 'Barbarian'
      settings = OpenStruct.new(use_analyze_combos: true, damaris_weapon_sets: {}, stances: {}, weapon_training: {},
                                charged_maneuvers: {}, doublestrike_trainables: [], aiming_trainables: [])
      game_state = GameState.allocate
      # initialize reads @aiming_trainables before it assigns it.
      game_state.instance_variable_set(:@aiming_trainables, [])
      game_state.send(:initialize, settings, double('EquipmentManager'))
      {
        'ct-accuracy-ready'              => 'You sense your combat accuracy decrease.',
        'ct-damage-ready'                => 'You sense your ability to land deadly blows decrease.',
        'ct-balance-ready'               => 'Your enhanced balance escapes you.',
        'ct-barbarian-whirlwind'         => 'Your inner fire roils with a rising desire to unleash a whirlwind attack!',
        'ct-barbarian-whirlwind-expired' => 'The whirlwind moment passes.'
      }.each { |key, game_line| expect_game_line_only(key, game_line) }
      expect_game_line_only('ct-barbarian-whirlwind-window', 'Your inner fire roils with a rising desire to unleash a whirlwind attack!')
      expect_game_line_only('ct-barbarian-whirlwind-window', 'The whirlwind moment passes.')
    end
  end

  describe 'CombatTrainer ct-spellcast' do
    it 'fires on the game lines only' do
      trainer = CombatTrainer.allocate
      allow(DRC).to receive(:bput)
      allow(GameState).to receive(:new)
      allow(SafetyProcess).to receive(:new)
      allow(trainer).to receive(:make_processes)
      trainer.setup(OpenStruct.new(default_stance: 'custom'))
      expect_game_line_only('ct-spellcast', 'Your target pattern has finished forming around the area.')
      expect(fires?('ct-spellcast', 'You feel fully prepared to cast your spell.')).to be true
    end
  end
end

# ===========================================================================
# GameState improved whirlwind window
#
# The game opens an improved-whirlwind window with 'Your inner fire roils
# ...' and closes it, unused, with 'The whirlwind moment passes.' Both lines
# can arrive while combat-trainer is busy elsewhere (skinning, looting), with
# no attack pass between them, and a new window can open right after. A real
# trace (a barbarian with a greatsword): roils 20:17:21, passes 20:17:31,
# roils 20:17:37, then the attack pass sent analyze accuracy and thrust
# until that window passed too at 20:17:47. The window to use is the one the
# last of the two lines describes.
# ===========================================================================
RSpec.describe GameState do
  describe 'improved whirlwind window' do
    let(:window_opens) { 'Your inner fire roils with a rising desire to unleash a whirlwind attack!' }
    let(:window_passes) { 'The whirlwind moment passes.' }

    include GameLineFeed

    # A whirlwinding barbarian's real GameState, so the matchers are the ones
    # initialize registers. One creature in the room, so the plain (room-wide)
    # whirlwind is never picked and analyze combos are off.
    def whirlwinding_barbarian
      DRStats.guild = 'Barbarian'
      DRRoom.npcs = ['goblin']
      settings = OpenStruct.new(use_analyze_combos: false, damaris_weapon_sets: {}, stances: {}, weapon_training: {},
                                charged_maneuvers: {}, doublestrike_trainables: [], aiming_trainables: [])
      game_state = GameState.allocate
      # initialize reads @aiming_trainables before it assigns it.
      game_state.instance_variable_set(:@aiming_trainables, [])
      game_state.send(:initialize, settings, double('EquipmentManager'))
      game_state.currently_whirlwinding = true
      game_state
    end

    # What AttackProcess does with the window each attack pass: the reset
    # first, then the melee verb.
    def attack_pass(game_state)
      game_state.reset_barb_whirlwind_flags_if_needed
      game_state.determine_whirlwind_action
    end

    after(:each) { Flags.matchers.keys.each { |key| Flags.delete(key) } }

    it 'whirlwinds on the next attack pass after the window opens' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)

      expect(attack_pass(game_state)).to eq('whirlwind')
    end

    it 'whirlwinds in a window that opened after an earlier one passed with no attack pass between' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      deliver(window_passes)
      deliver(window_opens)

      expect(attack_pass(game_state)).to eq('whirlwind')
    end

    it 'does not whirlwind once the window has passed with no attack pass in it' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      deliver(window_passes)

      expect(attack_pass(game_state)).to match(/\A(?:jab|feint)\z/)
    end

    it 'does not whirlwind when the window passes after the attack pass reset, before the verb is picked' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      game_state.reset_barb_whirlwind_flags_if_needed
      deliver(window_passes)

      expect(game_state.determine_whirlwind_action).to match(/\A(?:jab|feint)\z/)
    end

    it 'whirlwinds once per window, also after an earlier window passed unused' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      deliver(window_passes)
      deliver(window_opens)

      expect(attack_pass(game_state)).to eq('whirlwind')
      expect(attack_pass(game_state)).to match(/\A(?:jab|feint)\z/)
    end

    it 'whirlwinds in the next window after a used one passes' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      attack_pass(game_state)
      deliver(window_passes)
      attack_pass(game_state)
      deliver(window_opens)

      expect(attack_pass(game_state)).to eq('whirlwind')
    end

    it 'clears the roils and passes flags at the next attack pass once a window has passed' do
      game_state = whirlwinding_barbarian
      deliver(window_opens)
      deliver(window_passes)

      game_state.reset_barb_whirlwind_flags_if_needed

      expect(Flags['ct-barbarian-whirlwind']).to be false
      expect(Flags['ct-barbarian-whirlwind-expired']).to be false
    end

    it 'leaves the whirlwind flags alone at the attack pass of a character who is not a barbarian' do
      DRStats.guild = 'Warrior Mage'
      game_state = GameState.allocate

      game_state.reset_barb_whirlwind_flags_if_needed

      expect(Flags.flags.keys.grep(/whirlwind/)).to be_empty
    end

    it 'leaves no whirlwind matcher registered once the script ends' do
      whirlwinding_barbarian
      at_exit_blocks = []
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      # Another spec redefines the top-level before_dying as a no-op; hand the
      # block to Script.at_exit as the harness's own does.
      allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
      stub_const('SCRIPT_DIR', File.join(__dir__, 'no-combat-trainer-plugins-here'))
      allow(CombatTrainer).to receive(:new).and_return(double('CombatTrainer', start_combat: nil, mark_finished: nil, hidden_after_vanish?: false))

      run_lic_entry('combat-trainer.lic', 'GameState')
      at_exit_blocks.each(&:call)

      expect(Flags.matchers.keys.grep(/whirlwind/)).to be_empty
    ensure
      $COMBAT_TRAINER = nil
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_gempouch_spec.rb
# ###################################################################

# ===========================================================================
# LootProcess#stow_loot -- gem pouch swap when pouch is full
#
# Flow: stow_loot tries to stow an item. If the pouch-full flag fires
# (set by a game message matcher), the method drops the item, swaps
# the full pouch for a spare via DRCI.swap_out_full_gempouch?, then
# picks up the dropped gem.
# ===========================================================================
RSpec.describe LootProcess do
  def build_loot_process(**overrides)
    instance = LootProcess.allocate
    defaults = {
      tie_bundle: false,
      skin: false,
      dissect: false,
      dump_timer: Time.now,
      dump_junk: false,
      dump_item_count: 10,
      autoloot_container: nil,
      autoloot_gems: false,
      loot_bodies: true,
      lootables: [],
      gem_nouns: ['diamond'],
      box_nouns: [],
      box_loot_limit: nil,
      current_box_count: 0,
      loot_specials: [],
      gem_pouch_adjective: 'black',
      gem_pouch_noun: 'pouch',
      full_pouch_container: 'backpack',
      spare_gem_pouch_container: 'locker',
      tie_pouch: false,
      equipment_manager: double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil, is_listed_item?: false)
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def build_game_state(**attrs)
    defaults = {
      need_bundle: false,
      mob_died: false,
      npcs: [],
      skinnable?: false,
      finish_killing?: false,
      finish_spell_casting?: false,
      stowing?: false,
      currently_whirlwinding: false
    }
    state = instance_double(GameState, defaults.merge(attrs))
    allow(state).to receive(:unlootable)
    allow(state).to receive(:lootable?).and_return(true)
    state
  end

  describe '#stow_loot (pouch-full swap)' do
    before(:each) do
      # Allow all bput calls by default (stow, drop, etc.)
      allow(DRC).to receive(:bput).and_return('You put')
      allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(true)
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
    end

    context 'when pouch-full flag is set and swap succeeds' do
      let(:game_state) { build_game_state }

      before(:each) do
        Flags['container-full'] = nil
        # The pouch-full flag fires as a side effect during the stow bput call.
        # Simulate this by having the stow bput set the flag.
        allow(DRC).to receive(:bput).with(/^stow /, any_args) do
          Flags['ct-pouch-full'] = true
          'You put'
        end
      end

      it 'calls DRCI.swap_out_full_gempouch? with correct arguments' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(DRCI).to have_received(:swap_out_full_gempouch?).with(
          'black', 'pouch', 'backpack', 'locker', false
        )
      end

      it 'passes tie_pouch=true when configured' do
        instance = build_loot_process(tie_pouch: true)
        instance.send(:stow_loot, 'diamond', game_state)

        expect(DRCI).to have_received(:swap_out_full_gempouch?).with(
          'black', 'pouch', 'backpack', 'locker', true
        )
      end

      it 'picks up the dropped gem after successful swap' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(DRC).to have_received(:bput).with('stow gem', anything, anything, anything, anything, anything, anything, anything)
      end

      it 'does not mark item as unlootable' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(game_state).not_to have_received(:unlootable)
      end
    end

    context 'when pouch-full flag is set and swap fails' do
      let(:game_state) { build_game_state }

      before(:each) do
        Flags['container-full'] = nil
        allow(DRC).to receive(:bput).with(/^stow /, any_args) do
          Flags['ct-pouch-full'] = true
          'You put'
        end
        allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(false)
      end

      it 'marks item as unlootable' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(game_state).to have_received(:unlootable).with('diamond')
      end

      it 'does not try to pick up the gem' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(DRC).not_to have_received(:bput).with('stow gem', anything, anything, anything, anything, anything, anything, anything)
      end
    end

    context 'when pouch-full flag is set but no spare container configured' do
      let(:game_state) { build_game_state }

      before(:each) do
        Flags['container-full'] = nil
        allow(DRC).to receive(:bput).with(/^stow /, any_args) do
          Flags['ct-pouch-full'] = true
          'You put'
        end
      end

      it 'marks item unlootable without attempting swap' do
        instance = build_loot_process(spare_gem_pouch_container: nil)
        instance.send(:stow_loot, 'diamond', game_state)

        expect(game_state).to have_received(:unlootable).with('diamond')
        expect(DRCI).not_to have_received(:swap_out_full_gempouch?)
      end
    end

    context 'when pouch-full flag is not set' do
      let(:game_state) { build_game_state }

      before(:each) do
        Flags['ct-pouch-full'] = nil
        Flags['container-full'] = nil
      end

      it 'does not attempt to swap pouches' do
        instance = build_loot_process
        instance.send(:stow_loot, 'diamond', game_state)

        expect(DRCI).not_to have_received(:swap_out_full_gempouch?)
      end
    end
  end

  # The loot flags and the stow replies only match the game's own line. Other
  # players' speech, whispers and ESP reach the same matchers (lich-5 tests
  # every Flags matcher against every raw line, and bput returns the first line
  # any reply pattern matches) and must not make stow_loot drop the item, mark
  # it unlootable, re-stow it, or count a box it did not pick up.
  describe '#stow_loot ignores other players\' speech and ESP' do
    let(:game_state) { build_game_state }
    let(:sent) { [] }
    let(:loot_flag_keys) { %w[container-full ct-pouch-full pouch-needs-tie] }

    # Register the script's own Flags.add statement for key, evaluated inside
    # LootProcess the way initialize runs it.
    def register_loot_flag(key)
      require 'prism'
      source = File.read(File.join(__dir__, '..', 'combat-trainer.lic'))
      find = lambda do |node|
        return node if node.is_a?(Prism::CallNode) && node.name == :add && node.receiver&.slice == 'Flags' &&
                       node.arguments&.arguments&.first.is_a?(Prism::StringNode) && node.arguments.arguments.first.unescaped == key

        node.compact_child_nodes.each do |child|
          found = find.call(child)
          return found if found
        end
        nil
      end
      LootProcess.class_eval(find.call(Prism.parse(source).value).slice)
    end

    include GameLineFeed

    def esp_xml(text) = %(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>)
    def say_xml(text) = %(<preset id='speech'>Mallory says</preset>, "#{text}")
    def whisper_xml(text) = %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{text}"<popStream/>)
    def player_shapes(text) = [esp_xml(text), say_xml(text), whisper_xml(text)]
    def esp(text) = %([General][Mallory] "#{text}")
    def say(text) = %(Mallory says, "#{text}")
    def whisper(text) = %(Mallory whispers, "#{text}")

    # The stow reply arrives as `stow_lines` (stripped text, what bput reads);
    # `heard` raw lines reach the Flags while the stow is in flight.
    def stow_with(instance, item, stow_lines:, heard: [])
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        next 'You drop' if command.start_with?('drop')
        next 'You put' unless command.start_with?('stow')

        heard.each { |line| deliver(line) }
        game_reply(stow_lines, patterns)
      end
      instance.send(:stow_loot, item, game_state)
    end

    before(:each) do
      loot_flag_keys.each { |key| register_loot_flag(key) }
      allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(true)
      allow(DRCI).to receive(:tie_gem_pouch?).and_return(true)
    end

    after(:each) { loot_flag_keys.each { |key| Flags.delete(key) } }

    {
      'container-full'  => ["There isn't any more room in the eddy for that.", "There isn't any more room in my bag"],
      'ct-pouch-full'   => ['You think the soft gem pouch is too full to fit another gem into.', 'You think the pouch is too full to fit another gem into'],
      'pouch-needs-tie' => ["You've already got a wealth of gems in there!  You'd better tie it up before putting more gems inside.", "You've already got a wealth of gems in there!  You'd better tie it up before putting more gems inside."]
    }.each do |key, (game_line, spoken)|
      it "sets #{key} on the game's line" do
        deliver(game_line)
        expect(Flags[key]).to be_truthy
      end

      it "sets #{key} on the game's line behind the spell status" do
        deliver("<spell>None</spell>#{game_line}")
        expect(Flags[key]).to be_truthy
      end

      it "sets #{key} on the game's line behind the spell status that names the spell" do
        deliver("<spell exist='spell'>Gauge Flow</spell>#{game_line}")
        expect(Flags[key]).to be_truthy
      end

      it "leaves #{key} unset on ESP, say and whisper lines, even behind either shape of the spell status" do
        player_shapes(spoken).each do |line|
          deliver(line)
          deliver("<spell>None</spell>#{line}")
          deliver("<spell exist='spell'>Gauge Flow</spell>#{line}")
        end
        expect(Flags[key]).to be_falsey
      end
    end

    it 'keeps a stowed gem when another player speaks the container-full or pouch-full line' do
      heard = player_shapes("There isn't any more room in my bag") + player_shapes('You think the pouch is too full to fit another gem into')
      stow_with(build_loot_process(spare_gem_pouch_container: nil), 'diamond',
                stow_lines: ['You put your diamond in your black pouch.'], heard: heard)
      expect(sent).to eq(['stow diamond'])
      expect(game_state).not_to have_received(:unlootable)
    end

    it 'does not untie and re-stow when another player speaks the pouch-needs-tie line' do
      stow_with(build_loot_process, 'diamond', stow_lines: ['You put your diamond in your black pouch.'],
                                               heard: player_shapes("You've already got a wealth of gems in there!  You'd better tie it up before putting more gems inside."))
      expect(DRCI).not_to have_received(:tie_gem_pouch?)
      expect(sent).to eq(['stow diamond'])
    end

    it 'still drops the item and marks it unlootable on the game\'s container-full line' do
      stow_with(build_loot_process, 'diamond', stow_lines: ["There isn't any more room in the backpack for that."],
                                               heard: ["There isn't any more room in the backpack for that."])
      expect(sent).to eq(['stow diamond', 'drop diamond'])
      expect(game_state).to have_received(:unlootable).with('diamond')
    end

    it 'still swaps the pouch on the game\'s pouch-full line' do
      stow_with(build_loot_process, 'diamond', stow_lines: ['You put your diamond in your black pouch.'],
                                               heard: ['You think the black pouch is too full to fit another gem into.'])
      expect(DRCI).to have_received(:swap_out_full_gempouch?)
    end

    it 'does not count a box another player claims was picked up or put away' do
      instance = build_loot_process(box_nouns: ['strongbox'], box_loot_limit: 5, current_box_count: 0)
      [esp('You get a strongbox'), say('You pick up a strongbox'), whisper('You get the strongbox'),
       esp('You put your strongbox in your pack'), say('You put your strongbox away'), whisper('You put your strongbox in your sack')].each do |line|
        stow_with(instance, 'strongbox', stow_lines: [line, "There isn't any more room in the backpack for that."])
      end
      expect(instance.instance_variable_get(:@current_box_count)).to eq(0)
    end

    it 'counts a box the game says it put away' do
      instance = build_loot_process(box_nouns: ['strongbox'], box_loot_limit: 5, current_box_count: 0)
      stow_with(instance, 'strongbox', stow_lines: ["You put your strongbox in your traveler's pack."])
      expect(instance.instance_variable_get(:@current_box_count)).to eq(1)
    end

    it 'does not re-stow when another player says the item is already in the inventory' do
      [esp('that is already in your inventory'), say('Already in your inventory, silly'), whisper('already in your inventory')].each do |line|
        stow_with(build_loot_process, 'diamond', stow_lines: [line, 'You put your diamond in your black pouch.'])
      end
      expect(sent).to all(eq('stow diamond'))
    end

    it 'still re-stows as a gem on the game\'s already-in-inventory reply' do
      stow_with(build_loot_process, 'diamond', stow_lines: ['But that is already in your inventory.'])
      expect(sent).to include('stow gem')
    end
  end

  # lich-5's DRCI.fill_gem_pouch_with_container, which fill_pouch_with_autolooter
  # calls, registers a Flags matcher of its own named 'pouch-full' for the fill
  # and deletes it in an ensure. A matcher combat-trainer registered under that
  # name is replaced by lich-5's and then gone, so after the first autoloot fill
  # the game's "too full to fit another gem" line on a stow sets nothing, the
  # full pouch is never swapped and the gem is trashed (Emeshest, 2026-12-11).
  describe '#stow_loot after an autoloot fill of the gem pouch' do
    let(:game_state) { build_game_state }
    let(:sent) { [] }

    # Every Flags.add statement in LootProcess#initialize, evaluated inside
    # LootProcess the way initialize runs them, whatever names they use.
    def register_loot_process_flags
      require 'prism'
      source = File.read(File.join(__dir__, '..', 'combat-trainer.lic'))
      flag_adds = lambda do |node|
        return [node] if node.is_a?(Prism::CallNode) && node.name == :add && node.receiver&.slice == 'Flags'

        node.compact_child_nodes.flat_map { |child| flag_adds.call(child) }
      end
      find_node = lambda do |node, &match|
        return node if match.call(node)

        node.compact_child_nodes.each do |child|
          found = find_node.call(child, &match)
          return found if found
        end
        nil
      end
      loot_class = find_node.call(Prism.parse(source).value) { |n| n.is_a?(Prism::ClassNode) && n.constant_path.slice == 'LootProcess' }
      initialize = find_node.call(loot_class) { |n| n.is_a?(Prism::DefNode) && n.name == :initialize }
      flag_adds.call(initialize).each { |call| LootProcess.class_eval(call.slice) }
    end

    include GameLineFeed

    # What lich-5 DRCI.fill_gem_pouch_with_container does to the Flags around
    # its fill command (lib/dragonrealms/commons/common-items.rb, lich-5
    # fdcadce4a): Flags.add('pouch-full', /is too full to fit/) first, then
    # Flags.delete('pouch-full') in its ensure.
    def lich5_fill_gem_pouch_with_container
      allow(DRCI).to receive(:fill_gem_pouch_with_container) do |adjective, noun, source, *_rest|
        Flags.add('pouch-full', /is too full to fit/)
        begin
          DRC.bput("fill my #{adjective} #{noun} with my #{source}", 'You fill your')
        ensure
          Flags.delete('pouch-full')
        end
      end
    end

    before(:each) do
      register_loot_process_flags
      lich5_fill_gem_pouch_with_container
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
      allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(true)
      allow_any_instance_of(LootProcess).to receive(:pause)
    end

    after(:each) { Flags.matchers.keys.each { |key| Flags.delete(key) } }

    it 'drops the gem, swaps the full pouch and picks the gem up again' do
      loot = build_loot_process(gem_nouns: ['agate'], gem_pouch_adjective: 'soft', autoloot_container: 'lootsack',
                                autoloot_fill_gem_pouch_timer: Time.now - 999, autoloot_fill_gem_pouch_delay: 0,
                                full_pouch_container: nil, spare_gem_pouch_container: 'pack')
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        case command
        when 'stow agate'
          deliver('You pick up a <a exist="45142852" noun="agate">medium cyan agate</a>.')
          deliver('You think the <a exist="44765517" noun="pouch">soft gem pouch</a> is too full to fit another gem into.')
          'You pick up'
        when 'drop my agate' then 'You drop'
        when 'stow gem' then 'You pick up'
        else 'You fill your'
        end
      end

      loot.send(:fill_pouch_with_autolooter, game_state)
      loot.send(:stow_loot, 'agate', game_state)

      expect(sent).to eq(['fill my soft pouch with my lootsack', 'stow agate', 'drop my agate', 'stow gem'])
      expect(DRCI).to have_received(:swap_out_full_gempouch?).with('soft', 'pouch', nil, 'pack', false)
      expect(game_state).not_to have_received(:unlootable)
    end

    it 'swaps only for the stow the game called too full, not for the next gem that fits' do
      loot = build_loot_process(gem_nouns: %w[agate sapphire], gem_pouch_adjective: 'soft', autoloot_container: 'lootsack',
                                autoloot_fill_gem_pouch_timer: Time.now - 999, autoloot_fill_gem_pouch_delay: 0)
      allow(DRC).to receive(:bput) do |command, *_patterns|
        sent << command
        case command
        when 'stow agate'
          deliver('You pick up a <a exist="45142852" noun="agate">medium cyan agate</a>.')
          deliver('You think the <a exist="44765517" noun="pouch">soft gem pouch</a> is too full to fit another gem into.')
          'You pick up'
        when 'stow sapphire'
          deliver('You pick up a <a exist="45142851" noun="sapphire">tiny copper-colored sapphire</a>.')
          deliver('You open your <a exist="44765518" noun="pouch">pouch</a> and put the copper-colored sapphire inside, closing it once more.')
          'You pick up'
        when 'drop my agate' then 'You drop'
        when 'stow gem' then 'You pick up'
        else 'You fill your'
        end
      end

      loot.send(:fill_pouch_with_autolooter, game_state)
      loot.send(:stow_loot, 'agate', game_state)
      loot.send(:stow_loot, 'sapphire', game_state)

      expect(sent).to eq(['fill my soft pouch with my lootsack', 'stow agate', 'drop my agate', 'stow gem', 'stow sapphire'])
      expect(DRCI).to have_received(:swap_out_full_gempouch?).once
    end

    it 'leaves none of its loot matchers registered once the script ends' do
      at_exit_blocks = []
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      # Another spec redefines the top-level before_dying as a no-op; hand the
      # block to Script.at_exit as the harness's own does.
      allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
      stub_const('SCRIPT_DIR', File.join(__dir__, 'no-combat-trainer-plugins-here'))
      allow(CombatTrainer).to receive(:new).and_return(double('CombatTrainer', start_combat: nil, mark_finished: nil, hidden_after_vanish?: false))

      # The code after GameState: the before_dying block and the entry point.
      run_lic_entry('combat-trainer.lic', 'GameState')
      at_exit_blocks.each(&:call)

      expect(Flags.matchers).to be_empty
    ensure
      $COMBAT_TRAINER = nil
    end

    it "removes the hook that reads other players' corpse lines once the script ends" do
      at_exit_blocks = []
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
      stub_const('SCRIPT_DIR', File.join(__dir__, 'no-combat-trainer-plugins-here'))
      allow(CombatTrainer).to receive(:new).and_return(double('CombatTrainer', start_combat: nil, mark_finished: nil, hidden_after_vanish?: false))
      build_loot_process.send(:watch_others_corpse_work)
      expect(DownstreamHook.list).to include('combat-trainer-corpse-watch')

      run_lic_entry('combat-trainer.lic', 'GameState')
      at_exit_blocks.each(&:call)

      expect(DownstreamHook.list).not_to include('combat-trainer-corpse-watch')
    ensure
      $COMBAT_TRAINER = nil
      DownstreamHook.remove('combat-trainer-corpse-watch')
    end

    it "removes the hook that reads the target pattern's creature once the script ends" do
      at_exit_blocks = []
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
      stub_const('SCRIPT_DIR', File.join(__dir__, 'no-combat-trainer-plugins-here'))
      allow(CombatTrainer).to receive(:new).and_return(double('CombatTrainer', start_combat: nil, mark_finished: nil, hidden_after_vanish?: false))
      SpellProcess.new(OpenStruct.new(buff_spells: {}, offensive_spells: [], waggle_sets: { 'regalia' => {} }, avtalia_array: []),
                       double('EquipmentManager'))
      expect(DownstreamHook.list).to include('combat-trainer-pattern-target')

      run_lic_entry('combat-trainer.lic', 'GameState')
      at_exit_blocks.each(&:call)

      expect(DownstreamHook.list).not_to include('combat-trainer-pattern-target')
    ensure
      $COMBAT_TRAINER = nil
      DownstreamHook.remove('combat-trainer-pattern-target')
    end
  end

  # The box count behind at_box_limit?, which hunting-buddy's over_box_limit?
  # reads to end a boxes hunt. The game answers "stow <box>" from the ground
  # with "You put your <box> in your <container>." (every real box stow seen in
  # the logs of three hunters since November), so a box stowed that way has to
  # count, the re-stow after "already in your inventory" included.
  describe '#stow_loot box count' do
    include GameLineFeed

    let(:game_state) { build_game_state }
    let(:sent) { [] }

    # DRC.bput answers each command from the game's line for it, picked as
    # GameLineFeed#game_reply picks it. replies maps each command to that line.
    def stow_with_replies(instance, item, replies)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        game_reply([replies.fetch(command)], patterns)
      end
      instance.send(:stow_loot, item, game_state)
    end

    def box_count(instance) = instance.instance_variable_get(:@current_box_count)

    # data/base-items.yaml's box_nouns, the list initialize reads.
    def base_items_box_nouns
      YAML.unsafe_load_file(File.join(__dir__, '..', 'data', 'base-items.yaml'))['box_nouns']
    end

    before(:each) do
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
      allow_any_instance_of(LootProcess).to receive(:pause)
    end

    after(:each) { DRRoom.room_objs = [] }

    %w[box skippet caddy strongbox crate coffer trunk casket chest].each do |noun|
      it "counts a #{noun} the game puts away with \"You put your #{noun} in your traveler's pack.\"" do
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
        stow_with_replies(instance, noun, "stow #{noun}" => "You put your #{noun} in your traveler's pack.")
        expect(box_count(instance)).to eq(1)
      end
    end

    it 'reaches the box limit when the box that makes 30 of 30 is put away' do
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 29)
      expect(instance.at_box_limit?).to be(false)
      stow_with_replies(instance, 'strongbox', 'stow strongbox' => "You put your strongbox in your traveler's pack.")
      expect(instance.at_box_limit?).to be(true)
    end

    it "counts the box once when it is re-stowed by its last two words after \"already in your inventory\" (a worn crate shares the noun)" do
      DRRoom.room_objs = ['moldy ironwood crate', 'tiny mint green bloodstone', 'worm-eaten deobar crate']
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
      stow_with_replies(instance, 'crate',
                        'stow crate'          => 'But that is already in your inventory.',
                        'stow ironwood crate' => "You put your crate in your traveler's pack.")
      expect(sent).to eq(['stow crate', 'stow ironwood crate'])
      expect(box_count(instance)).to eq(1)
    end

    # When the worn crate is an ironwood crate too, the two-word re-stow is
    # also "already in your inventory" and falls through to "stow other". The
    # reply to that retry is the one that says whether the box was put away.
    it 'counts the box once when the two-word re-stow is "already in your inventory" too and "stow other" puts it away' do
      DRRoom.room_objs = ['moldy ironwood crate', 'tiny mint green bloodstone']
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
      stow_with_replies(instance, 'crate',
                        'stow crate'                => 'But that is already in your inventory.',
                        'stow ironwood crate'       => 'But that is already in your inventory.',
                        'stow other ironwood crate' => "You put your crate in your traveler's pack.")
      expect(sent).to eq(['stow crate', 'stow ironwood crate', 'stow other ironwood crate'])
      expect(box_count(instance)).to eq(1)
    end

    # The decay patterns in the stow replies match from the start of the line
    # and return all of it, so the count must only go by a reply that begins
    # with "You put", "You pick up" or "You get". This line is made up to show
    # that: a "you get" further along the returned text is not a stow.
    it 'does not count a box whose returned reply only has "you get" partway along: "Just as you get hold of it, the strongbox rapidly decays away."' do
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
      stow_with_replies(instance, 'strongbox',
                        'stow strongbox' => 'Just as you get hold of it, the strongbox rapidly decays away.')
      expect(box_count(instance)).to eq(0)
    end

    it 'still counts the "You pick up" and "You get" replies it has always counted' do
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
      stow_with_replies(instance, 'coffer', 'stow coffer' => 'You pick up a battered iron coffer.')
      stow_with_replies(instance, 'chest', 'stow chest' => 'You get a steel chest.')
      expect(box_count(instance)).to eq(2)
    end

    {
      'Stow what?  Type \'STOW HELP\' for details.'              => 'caddy',
      'You stop as you realize the mahogany caddy is not yours.' => 'caddy',
      'You stop as you realize the steel chest is not yours.'    => 'chest'
    }.each do |line, noun|
      it "does not count a #{noun} the game does not put away: #{line.inspect}" do
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
        stow_with_replies(instance, noun, "stow #{noun}" => line)
        expect(box_count(instance)).to eq(0)
      end
    end

    it 'does not count an item that is not a box when the game puts it away' do
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
      stow_with_replies(instance, 'diamond', 'stow diamond' => 'You put your diamond in your black pouch.')
      expect(box_count(instance)).to eq(0)
    end

    it 'leaves the count alone when no box_loot_limit is set, as in base.yaml' do
      instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: nil, current_box_count: 0)
      stow_with_replies(instance, 'strongbox', 'stow strongbox' => "You put your strongbox in your traveler's pack.")
      expect(box_count(instance)).to eq(0)
      expect(instance.at_box_limit?).to be(false)
    end

    # Saelia's log, 2026-12-10 17:29:34 UTC: two crates lay on the ground and
    # she wears a crate. She put the ironwood crate away, then sent "stow crate"
    # for the worm-eaten deobar crate. Jazriel picked that crate up before the
    # game answered, the game matched her worn crate ("But that is already in
    # your inventory."), and the re-stow by the box's last two words found no
    # crate on the ground. The script then sent a bare "stow ", which stows
    # whatever is in hand: the weapon, mid-fight (her hands were empty that
    # time, so the game said "Stow what?").
    context 'when another player picks the box up before the re-stow by its last two words' do
      # The room after "Jazriel picks up a worm-eaten deobar crate." (the
      # items in her "You also see" line; the moradu are NPCs, not room objs).
      let(:room_after_jazriel) do
        ['tiny mint green bloodstone', 'tiny pink sapphire', 'ice-edged sword', 'embroidery needle',
         'Famous Faces Darkensi card', 'Famous Faces Bembo card', 'Imperial dira', 'Moon Mage Guild Crest card',
         'medium pewter bar']
      end
      let(:replies) do
        { 'stow crate' => 'But that is already in your inventory.',
          'stow '      => "Stow what?  Type 'STOW HELP' for details." }
      end

      it 'sends only "stow crate", never a bare "stow ", and counts no box' do
        DRRoom.room_objs = room_after_jazriel
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)

        stow_with_replies(instance, 'crate', replies)

        expect(sent).to eq(['stow crate'])
        expect(box_count(instance)).to eq(0)
      end

      # In game, Lich's NilClass patch makes nil.split return [], so the
      # missing crate became "" and then the bare "stow " (rspec does not load
      # that patch, so without this stub the old code raised instead).
      it 'sends only "stow crate" under Lich, where nil.split returns []' do
        DRRoom.room_objs = room_after_jazriel
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
        lich_nil_split

        stow_with_replies(instance, 'crate', replies)

        expect(sent).to eq(['stow crate'])
      end

      # nil.split answers [] as under Lich, in this example only (rspec-mocks
      # resets nil after it).
      def lich_nil_split
        config = RSpec::Mocks.configuration
        previous = config.allow_message_expectations_on_nil
        config.allow_message_expectations_on_nil = true
        allow(nil).to receive(:split).and_return([])
      ensure
        config.allow_message_expectations_on_nil = previous
      end

      it 'says, in debug mode, that no crate is left on the ground to stow' do
        DRRoom.room_objs = room_after_jazriel
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
        allow(instance).to receive(:echo)
        $debug_mode_ct = true

        stow_with_replies(instance, 'crate', replies)

        expect(instance).to have_received(:echo).with('stow_loot: no crate left on the ground to stow, skipping it')
      ensure
        $debug_mode_ct = false
      end

      it 'says nothing about the missing crate outside debug mode' do
        DRRoom.room_objs = room_after_jazriel
        instance = build_loot_process(box_nouns: base_items_box_nouns, box_loot_limit: 30, current_box_count: 0)
        allow(instance).to receive(:echo)
        $debug_mode_ct = false

        stow_with_replies(instance, 'crate', replies)

        expect(instance).not_to have_received(:echo)
      end
    end
  end

  # Regression: a stray blank/nil entry in the lootables list -- e.g. an empty
  # line in a profile's loot_additions YAML, which parses to nil -- must be
  # dropped before it reaches the stow path. A nil raises on item.split (and on
  # GameState#lootable?'s downcase); an empty string builds a bare "stow " that
  # the game applies to whatever is in hand, stowing the character's weapon
  # mid-combat and leaving them punching barehanded.
  describe '#stow_lootables with a blank or nil lootable entry' do
    before(:each) do
      allow(DRC).to receive(:bput).and_return('You put')
      $left_hand = nil
      $right_hand = nil
      DRRoom.room_objs = ['a pale seahorse sapphire']
    end

    it 'does not fire a bare stow (which would stow a held weapon) for an empty entry' do
      gs = build_game_state(sheath_whirlwind_offhand: nil, wield_whirlwind_offhand: nil)
      instance = build_loot_process(lootables: ['sapphire', ''])
      instance.send(:stow_lootables, gs)
      expect(DRC).not_to have_received(:bput).with(/\Astow\s*\z/, any_args)
    end

    it 'does not raise on a nil entry and still loots valid items' do
      gs = build_game_state(sheath_whirlwind_offhand: nil, wield_whirlwind_offhand: nil)
      instance = build_loot_process(lootables: [nil, 'sapphire'])
      expect { instance.send(:stow_lootables, gs) }.not_to raise_error
      expect(DRC).to have_received(:bput).with('stow sapphire', any_args)
    end
  end

  # What stow_lootables picks up from the ground: each lootable item the room
  # holds, one stow per copy, in the order of the lootables list. It skips what
  # GameState has marked unlootable, and boxes once box_loot_limit is reached.
  # These hold however the items on the ground come to be found.
  describe '#stow_lootables: what it picks up from the ground' do
    include GameLineFeed

    let(:sent) { [] }
    let(:events) { [] }

    # DRC.bput answers each command from replies (an Array gives one line per
    # send of that command, in order), or puts the item away when the command
    # is not listed, as GameLineFeed#game_reply picks the line. Every command
    # and whirlwind step goes into events, in order.
    def loot_with_replies(instance, game_state, replies = {})
      allow(game_state).to receive(:sheath_whirlwind_offhand) { events << :sheath_offhand }
      allow(game_state).to receive(:wield_whirlwind_offhand) { events << :wield_offhand }
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        events << command
        reply = replies[command]
        line = reply.is_a?(Array) ? reply.shift : reply
        game_reply([line || "You put your #{command.delete_prefix('stow ')} in your traveler's pack."], patterns)
      end
      instance.send(:stow_lootables, game_state)
    end

    before(:each) do
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
      $left_hand = nil
      $right_hand = nil
    end

    after(:each) { DRRoom.room_objs = [] }

    it 'stows each lootable item on the ground in the order of the lootables list, not the room' do
      DRRoom.room_objs = ['tiny mint green bloodstone', 'tiny pink sapphire']
      instance = build_loot_process(lootables: %w[sapphire bloodstone])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(sent).to eq(['stow sapphire', 'stow bloodstone'])
    end

    it 'sends one stow for each copy on the ground: two sapphires, two "stow sapphire"' do
      DRRoom.room_objs = ['tiny pink sapphire', 'pale seahorse sapphire']
      instance = build_loot_process(lootables: ['sapphire'])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(sent).to eq(['stow sapphire', 'stow sapphire'])
    end

    it 'leaves an item GameState marked unlootable on the ground and still stows the rest' do
      DRRoom.room_objs = ['tiny pink sapphire', 'tiny mint green bloodstone']
      instance = build_loot_process(lootables: %w[sapphire bloodstone])
      allow(instance).to receive(:pause)
      game_state = build_game_state
      allow(game_state).to receive(:lootable?) { |item| item != 'sapphire' }

      loot_with_replies(instance, game_state)

      expect(sent).to eq(['stow bloodstone'])
    end

    it 'does nothing when loot_bodies is off: no stow, no whirlwind sheath, no pause' do
      DRRoom.room_objs = ['tiny pink sapphire']
      instance = build_loot_process(loot_bodies: false, lootables: ['sapphire'])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(events).to eq([])
      expect(instance).not_to have_received(:pause)
    end

    it 'sends nothing, does not pause and does not glance when no lootable item is on the ground' do
      DRRoom.room_objs = ['ice-edged sword', 'embroidery needle']
      instance = build_loot_process(lootables: %w[sapphire bloodstone])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(events).to eq([])
      expect(instance).not_to have_received(:pause)
    end

    it 'pauses a second after the stows before it checks the hands' do
      DRRoom.room_objs = ['tiny pink sapphire']
      instance = build_loot_process(lootables: ['sapphire'])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(instance).to have_received(:pause).with(1).once
    end

    it 'sheathes the whirlwind offhand once before the first stow and wields it once after the last' do
      DRRoom.room_objs = ['tiny pink sapphire', 'tiny mint green bloodstone']
      instance = build_loot_process(lootables: %w[sapphire bloodstone])
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(events).to eq([:sheath_offhand, 'stow sapphire', 'stow bloodstone', :wield_offhand])
    end

    # Another player picks the second sapphire up between the room listing and
    # the stow. "Stow what?" is one of the stow replies the script lists.
    it 'carries on to the next item when a copy is gone before its stow ("Stow what?"), and marks nothing unlootable' do
      DRRoom.room_objs = ['tiny pink sapphire', 'pale seahorse sapphire', 'tiny mint green bloodstone']
      instance = build_loot_process(lootables: %w[sapphire bloodstone])
      allow(instance).to receive(:pause)
      game_state = build_game_state

      loot_with_replies(instance, game_state,
                        'stow sapphire' => ['You put your sapphire in your black pouch.',
                                            "Stow what?  Type 'STOW HELP' for details."])

      expect(events).to eq([:sheath_offhand, 'stow sapphire', 'stow sapphire', 'stow bloodstone', :wield_offhand])
      expect(game_state).not_to have_received(:unlootable)
    end

    context 'with a box_loot_limit of 30' do
      it 'leaves a box on the ground once 30 of 30 boxes are stowed, and still stows the gem beside it' do
        DRRoom.room_objs = ['iron strongbox', 'tiny pink sapphire']
        instance = build_loot_process(lootables: %w[strongbox sapphire], box_nouns: ['strongbox'],
                                      box_loot_limit: 30, current_box_count: 30)
        allow(instance).to receive(:pause)

        loot_with_replies(instance, build_game_state)

        expect(sent).to eq(['stow sapphire'])
      end

      it 'stows the box that makes 30 of 30 when 29 are stowed' do
        DRRoom.room_objs = ['iron strongbox', 'tiny pink sapphire']
        instance = build_loot_process(lootables: %w[strongbox sapphire], box_nouns: ['strongbox'],
                                      box_loot_limit: 30, current_box_count: 29)
        allow(instance).to receive(:pause)

        loot_with_replies(instance, build_game_state)

        expect(sent).to eq(['stow strongbox', 'stow sapphire'])
        expect(instance.at_box_limit?).to be(true)
      end
    end

    it 'stows a box however many are stowed when no box_loot_limit is set, as in base.yaml' do
      DRRoom.room_objs = ['iron strongbox']
      instance = build_loot_process(lootables: ['strongbox'], box_nouns: ['strongbox'],
                                    box_loot_limit: nil, current_box_count: 500)
      allow(instance).to receive(:pause)

      loot_with_replies(instance, build_game_state)

      expect(sent).to eq(['stow strongbox'])
    end
  end

  # How stow_lootables finds a lootable item among DRRoom.room_objs, the item
  # names from the room listing: the item's words in order, from a word start,
  # ending the name. A room listing cut short ("and some other stuff") still
  # relies on this name match. The room object names below are fixtures, not
  # quoted game lines; the lootables are entries from data/base-items.yaml.
  describe '#stow_lootables matching item names in DRRoom.room_objs' do
    include GameLineFeed

    let(:sent) { [] }

    def loot(instance)
      allow(instance).to receive(:pause)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        game_reply(["You put your #{command.delete_prefix('stow ')} in your traveler's pack."], patterns)
      end
      instance.send(:stow_lootables, build_game_state(sheath_whirlwind_offhand: nil, wield_whirlwind_offhand: nil))
    end

    def base_items(key)
      YAML.unsafe_load_file(File.join(__dir__, '..', 'data', 'base-items.yaml'))[key]
    end

    before(:each) do
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
      $left_hand = nil
      $right_hand = nil
    end

    after(:each) { DRRoom.room_objs = [] }

    it 'matches a two-word lootable with other words between its two words: "ivory tooth" in "yellowed ivory wolf tooth"' do
      DRRoom.room_objs = ['yellowed ivory wolf tooth']
      instance = build_loot_process(lootables: ['ivory tooth'])

      loot(instance)

      expect(sent).to eq(['stow ivory tooth'])
    end

    it 'matches only where the name ends: "gold coins" on the ground is stowed as "gold coins", never also as "gold coin"' do
      DRRoom.room_objs = ['gold coins']
      instance = build_loot_process(lootables: base_items('lootables'))

      loot(instance)

      expect(sent).to eq(['stow gold coins'])
    end

    it 'matches only from a word start: an "iron strongbox" is stowed as "strongbox", never also as "box"' do
      DRRoom.room_objs = ['iron strongbox']
      instance = build_loot_process(lootables: base_items('box_nouns'), box_nouns: base_items('box_nouns'))

      loot(instance)

      expect(sent).to eq(['stow strongbox'])
    end
  end

  describe '#stow_loot with a loot_specials entry' do
    include GameLineFeed

    let(:game_state) { build_game_state }
    let(:specials) { [{ 'name' => 'bloodstone', 'bag' => 'gem jar' }] }

    before(:each) do
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      allow_any_instance_of(LootProcess).to receive(:pause)
    end

    it 'picks the item up and puts it in the bag the entry names, with no "stow" sent' do
      allow(DRCI).to receive(:get_item_unsafe).with('bloodstone').and_return(true)
      sent = bput_replying("You put your bloodstone in your traveler's pack.")
      instance = build_loot_process(loot_specials: specials)

      instance.send(:stow_loot, 'bloodstone', game_state)

      expect(DRCI).to have_received(:put_away_item?).with('bloodstone', 'gem jar')
      expect(sent).to eq([])
    end

    it 'stows an item no entry names the usual way, without picking it up for a bag' do
      allow(DRCI).to receive(:get_item_unsafe).and_return(true)
      sent = bput_replying('You put your sapphire in your black pouch.')
      instance = build_loot_process(loot_specials: specials)

      instance.send(:stow_loot, 'sapphire', game_state)

      expect(DRCI).not_to have_received(:get_item_unsafe)
      expect(DRCI).not_to have_received(:put_away_item?)
      expect(sent).to eq(['stow sapphire'])
    end

    it 'does not put anything in the bag when the pick-up fails, and sends the usual stow' do
      allow(DRCI).to receive(:get_item_unsafe).with('bloodstone').and_return(false)
      sent = bput_replying("Stow what?  Type 'STOW HELP' for details.")
      instance = build_loot_process(loot_specials: specials)

      instance.send(:stow_loot, 'bloodstone', game_state)

      expect(DRCI).not_to have_received(:put_away_item?)
      expect(sent).to eq(['stow bloodstone'])
    end

    it 'stows the item it picked up the usual way when the bag will not take it' do
      allow(DRCI).to receive(:get_item_unsafe).with('bloodstone').and_return(true)
      allow(DRCI).to receive(:put_away_item?).with('bloodstone', 'gem jar').and_return(false)
      sent = bput_replying('You put your bloodstone in your black pouch.')
      instance = build_loot_process(loot_specials: specials)

      instance.send(:stow_loot, 'bloodstone', game_state)

      expect(sent).to eq(['stow bloodstone'])
    end
  end

  # Each stow starts from clear flags, so a container-full, pouch-needs-tie or
  # pouch-full line from an earlier stow never acts on this one.
  describe '#stow_loot with a flag left set by an earlier stow' do
    include GameLineFeed

    let(:game_state) { build_game_state }

    before(:each) do
      %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil }
      allow(DRCI).to receive(:get_item_unsafe).and_return(false)
      allow(DRCI).to receive(:swap_out_full_gempouch?).and_return(true)
      allow(DRCI).to receive(:tie_gem_pouch?).and_return(true)
      allow_any_instance_of(LootProcess).to receive(:pause)
    end

    after(:each) { %w[container-full ct-pouch-full pouch-needs-tie].each { |key| Flags[key] = nil } }

    it 'ignores a stale pouch-full flag: no drop, no pouch swap, the gem stays lootable' do
      Flags['ct-pouch-full'] = true
      sent = bput_replying('You put your diamond in your black pouch.')
      instance = build_loot_process

      instance.send(:stow_loot, 'diamond', game_state)

      expect(sent).to eq(['stow diamond'])
      expect(DRCI).not_to have_received(:swap_out_full_gempouch?)
      expect(game_state).not_to have_received(:unlootable)
    end

    it 'ignores a stale container-full flag: no drop, the item stays lootable' do
      Flags['container-full'] = true
      sent = bput_replying('You put your diamond in your black pouch.')
      instance = build_loot_process

      instance.send(:stow_loot, 'diamond', game_state)

      expect(sent).to eq(['stow diamond'])
      expect(game_state).not_to have_received(:unlootable)
    end

    it 'ignores a stale pouch-needs-tie flag: no tie, no second stow' do
      Flags['pouch-needs-tie'] = true
      sent = bput_replying('You put your diamond in your black pouch.')
      instance = build_loot_process

      instance.send(:stow_loot, 'diamond', game_state)

      expect(sent).to eq(['stow diamond'])
      expect(DRCI).not_to have_received(:tie_gem_pouch?)
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_force_cleanup_spec.rb
# ###################################################################

# ===========================================================================
# GameState#force_cleanup specs
#
# Validates that force_cleanup advances the cleanup state machine past the
# 'kill' phase, and is a no-op in all other states. This is the safety net
# for when finishing the last mob takes too long (e.g. ranged weapons with
# long aim cycles in multi-mob areas).
# ===========================================================================
RSpec.describe GameState do
  def build_game_state(**overrides)
    instance = GameState.allocate
    defaults = {
      clean_up_step: nil,
      skip_last_kill: false,
      stop_on_bleeding: false
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  describe '#force_cleanup' do
    context 'when in the kill phase' do
      it 'advances to clear_magic' do
        gs = build_game_state(clean_up_step: 'kill')

        gs.force_cleanup

        expect(gs.finish_killing?).to be false
        expect(gs.finish_spell_casting?).to be true
      end

      it 'is idempotent -- calling twice stays at clear_magic' do
        gs = build_game_state(clean_up_step: 'kill')

        gs.force_cleanup
        gs.force_cleanup

        expect(gs.finish_spell_casting?).to be true
      end
    end

    # ------------------------------------------------------------------
    # Adversarial: force_cleanup must not disrupt cleanup states that have
    # already progressed past 'kill'. A bug here could skip stowing or
    # cause the state machine to regress.
    # ------------------------------------------------------------------
    shared_examples 'no-op for non-kill phase' do |phase, description|
      context "when in the #{description} phase (#{phase.inspect})" do
        it 'does not change the cleanup step' do
          gs = build_game_state(clean_up_step: phase)

          gs.force_cleanup

          expect(gs.instance_variable_get(:@clean_up_step)).to eq(phase)
        end
      end
    end

    include_examples 'no-op for non-kill phase', nil, 'not yet cleaning up'
    include_examples 'no-op for non-kill phase', 'clear_magic', 'clear_magic'
    include_examples 'no-op for non-kill phase', 'dismiss_pet', 'dismiss_pet'
    include_examples 'no-op for non-kill phase', 'stow', 'stow'
    include_examples 'no-op for non-kill phase', 'done', 'done'

    # ------------------------------------------------------------------
    # Adversarial: garbage or unexpected values must not be treated as
    # 'kill'. The guard is an equality check, not a pattern match.
    # ------------------------------------------------------------------
    context 'when clean_up_step has an unexpected value' do
      it 'does not change the cleanup step' do
        gs = build_game_state(clean_up_step: 'bogus')

        gs.force_cleanup

        expect(gs.instance_variable_get(:@clean_up_step)).to eq('bogus')
      end
    end
  end

  # ===========================================================================
  # next_clean_up_step interaction with force_cleanup
  #
  # Validates that the normal state machine and force_cleanup compose
  # correctly -- force_cleanup mid-kill should allow normal progression
  # to resume from clear_magic onward.
  # ===========================================================================
  describe '#next_clean_up_step after force_cleanup' do
    it 'resumes normal progression from clear_magic through done' do
      gs = build_game_state(clean_up_step: 'kill')

      gs.force_cleanup
      expect(gs.finish_spell_casting?).to be true

      gs.next_clean_up_step
      expect(gs.dismiss_pet?).to be true

      gs.next_clean_up_step
      expect(gs.stowing?).to be true

      gs.next_clean_up_step
      expect(gs.done_cleaning_up?).to be true
    end
  end

  # ===========================================================================
  # next_clean_up_step with skip_last_kill
  #
  # When skip_last_kill is true, next_clean_up_step skips 'kill' entirely.
  # force_cleanup should never be needed, but if called on the resulting
  # 'clear_magic' state it must be a no-op.
  # ===========================================================================
  describe '#next_clean_up_step with skip_last_kill' do
    it 'skips kill and goes directly to clear_magic' do
      gs = build_game_state(skip_last_kill: true)

      gs.next_clean_up_step

      expect(gs.finish_killing?).to be false
      expect(gs.finish_spell_casting?).to be true
    end

    it 'force_cleanup is a no-op when skip_last_kill already skipped kill' do
      gs = build_game_state(skip_last_kill: true)

      gs.next_clean_up_step
      gs.force_cleanup

      expect(gs.finish_spell_casting?).to be true
    end
  end

  # ===========================================================================
  # Predicate consistency
  #
  # Validates that the predicates agree with the state after force_cleanup.
  # A mismatch here could cause the main loop to get stuck or skip steps.
  # ===========================================================================
  describe 'predicate consistency after force_cleanup' do
    it 'cleaning_up? remains true' do
      gs = build_game_state(clean_up_step: 'kill')

      gs.force_cleanup

      expect(gs.cleaning_up?).to be true
    end

    it 'done_cleaning_up? is false' do
      gs = build_game_state(clean_up_step: 'kill')

      gs.force_cleanup

      expect(gs.done_cleaning_up?).to be false
    end

    it 'finish_killing? is false' do
      gs = build_game_state(clean_up_step: 'kill')

      gs.force_cleanup

      expect(gs.finish_killing?).to be false
    end

    it 'stowing? is false' do
      gs = build_game_state(clean_up_step: 'kill')

      gs.force_cleanup

      expect(gs.stowing?).to be false
    end
  end
end

# ###################################################################
# MERGED FROM spec/combat_trainer_almanac_spec.rb
# ###################################################################

RSpec.describe TrainerProcess do
  def build_trainer(**overrides)
    instance = TrainerProcess.allocate
    defaults = {
      almanac: 'almanac',
      almanac_skills: [],
      almanac_priority_skills: [],
      equipment_manager: double('EquipmentManager')
    }
    defaults.merge(overrides).each do |k, v|
      instance.instance_variable_set(:"@#{k}", v)
    end
    instance
  end

  def build_game_state(**attrs)
    defaults = {
      currently_whirlwinding: false,
      npcs: []
    }
    state = instance_double(GameState, defaults.merge(attrs))
    allow(state).to receive(:sheath_whirlwind_offhand)
    allow(state).to receive(:wield_whirlwind_offhand)
    allow(state).to receive(:engage_slow)
    state
  end

  describe '#use_almanac' do
    before(:each) do
      allow(DRC).to receive(:retreat)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      allow(DRCI).to receive(:get_item_if_not_held?).and_return(true)
      allow(DRCI).to receive(:in_hands?).and_return(true)
      allow(DRCI).to receive(:exists?).and_return(true)
      allow(DRCI).to receive(:put_away_item?).and_return(true)
      UserVars.almanac_last_use = Time.now - 700
    end

    # -----------------------------------------------------------------
    # Early return guards
    # -----------------------------------------------------------------
    context 'when @almanac is nil' do
      it 'returns immediately without any game commands' do
        trainer = build_trainer(almanac: nil)
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:retreat)
        expect(DRCI).not_to have_received(:get_item_if_not_held?)
      end
    end

    context 'when cooldown has not elapsed' do
      it 'returns immediately without any game commands' do
        trainer = build_trainer
        game_state = build_game_state
        UserVars.almanac_last_use = Time.now

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:retreat)
        expect(DRCI).not_to have_received(:get_item_if_not_held?)
      end
    end

    context 'when left hand is full and not whirlwinding' do
      it 'returns immediately' do
        $left_hand = 'sword'
        trainer = build_trainer
        game_state = build_game_state(currently_whirlwinding: false)

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:retreat)
      end
    end

    # -----------------------------------------------------------------
    # Almanac script delegation
    # -----------------------------------------------------------------
    context 'when almanac script is running' do
      before(:each) do
        allow(Script).to receive(:running?).with('almanac').and_return(true)
      end

      it 'delegates to $ALMANAC.use_almanac' do
        almanac_script = double('AlmanacScript')
        $ALMANAC = almanac_script
        allow(almanac_script).to receive(:use_almanac).and_return(:ok)

        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(almanac_script).to have_received(:use_almanac)
        expect(DRCI).not_to have_received(:get_item_if_not_held?)
      end

      it 'disables almanac when script returns :not_found' do
        almanac_script = double('AlmanacScript')
        $ALMANAC = almanac_script
        allow(almanac_script).to receive(:use_almanac).and_return(:not_found)

        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(trainer.instance_variable_get(:@almanac)).to be_nil
      end

      it 're-wields whirlwind offhand after delegation' do
        almanac_script = double('AlmanacScript')
        $ALMANAC = almanac_script
        allow(almanac_script).to receive(:use_almanac).and_return(:ok)

        trainer = build_trainer
        game_state = build_game_state(currently_whirlwinding: true)

        trainer.send(:use_almanac, game_state)

        expect(game_state).to have_received(:wield_whirlwind_offhand)
      end
    end

    # -----------------------------------------------------------------
    # Successful almanac usage (inline, no almanac script)
    # -----------------------------------------------------------------
    context 'when almanac is retrieved successfully' do
      before(:each) do
        allow(Script).to receive(:running?).with('almanac').and_return(false)
      end

      it 'retreats and engages slow before getting the almanac' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).to have_received(:retreat).ordered
        expect(game_state).to have_received(:engage_slow).ordered
      end

      it 'studies the almanac and puts it away' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).to have_received(:bput).with('study my almanac', anything, anything, anything)
        expect(DRCI).to have_received(:put_away_item?).with('almanac')
      end

      it 'updates the cooldown timer' do
        trainer = build_trainer
        game_state = build_game_state
        before_time = Time.now

        trainer.send(:use_almanac, game_state)

        expect(UserVars.almanac_last_use).to be >= before_time
      end

      it 'does not turn the almanac when no training_skill is set' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:bput).with(/^turn almanac/, anything, anything)
      end

      it 'turns the almanac to the training skill when almanac_skills are configured' do
        allow(DRSkill).to receive(:getxp).and_return(5)
        allow(DRSkill).to receive(:getrank).and_return(100)

        trainer = build_trainer(almanac_skills: ['Scholarship'])
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).to have_received(:bput).with('turn almanac to Scholarship', 'You turn', 'You attempt to turn')
      end

      it 'prefers priority skills over regular almanac skills' do
        allow(DRSkill).to receive(:getxp).and_return(5)
        allow(DRSkill).to receive(:getrank).and_return(100)

        trainer = build_trainer(
          almanac_skills: ['Scholarship'],
          almanac_priority_skills: ['Tactics']
        )
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).to have_received(:bput).with('turn almanac to Tactics', 'You turn', 'You attempt to turn')
      end

      it 're-wields whirlwind offhand after studying' do
        trainer = build_trainer
        game_state = build_game_state(currently_whirlwinding: true)

        trainer.send(:use_almanac, game_state)

        expect(game_state).to have_received(:wield_whirlwind_offhand)
      end

      it 'sheaths whirlwind offhand before getting the almanac' do
        trainer = build_trainer
        game_state = build_game_state(currently_whirlwinding: true)

        trainer.send(:use_almanac, game_state)

        expect(game_state).to have_received(:sheath_whirlwind_offhand)
      end
    end

    # -----------------------------------------------------------------
    # Almanac not found -- disables for the hunt
    # -----------------------------------------------------------------
    context 'when almanac is not found in inventory' do
      before(:each) do
        allow(Script).to receive(:running?).with('almanac').and_return(false)
        allow(DRCI).to receive(:get_item_if_not_held?).and_return(false)
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRCI).to receive(:exists?).and_return(false)
      end

      it 'disables almanac usage for the rest of the hunt' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(trainer.instance_variable_get(:@almanac)).to be_nil
      end

      it 'does not attempt to study or stow' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:bput).with(/study/, anything, anything, anything)
        expect(DRCI).not_to have_received(:put_away_item?)
      end

      it 'does not update the cooldown timer' do
        trainer = build_trainer
        game_state = build_game_state
        UserVars.almanac_last_use = Time.now - 700
        old_time = UserVars.almanac_last_use

        trainer.send(:use_almanac, game_state)

        expect(UserVars.almanac_last_use).to eq(old_time)
      end

      it 're-wields whirlwind offhand even on failure' do
        trainer = build_trainer
        game_state = build_game_state(currently_whirlwinding: true)

        trainer.send(:use_almanac, game_state)

        expect(game_state).to have_received(:wield_whirlwind_offhand)
      end
    end

    # -----------------------------------------------------------------
    # Hands full -- almanac exists but could not be retrieved
    # -----------------------------------------------------------------
    context 'when hands are full but almanac exists' do
      before(:each) do
        allow(Script).to receive(:running?).with('almanac').and_return(false)
        allow(DRCI).to receive(:get_item_if_not_held?).and_return(false)
        allow(DRCI).to receive(:in_hands?).and_return(false)
        allow(DRCI).to receive(:exists?).and_return(true)
      end

      it 'does not disable almanac usage' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(trainer.instance_variable_get(:@almanac)).to eq('almanac')
      end

      it 'returns without studying or stowing' do
        trainer = build_trainer
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).not_to have_received(:bput).with(/study/, anything, anything, anything)
        expect(DRCI).not_to have_received(:put_away_item?)
      end
    end

    # -----------------------------------------------------------------
    # Skill selection edge cases
    # -----------------------------------------------------------------
    context 'when all almanac_skills are at mindstate 18+' do
      before(:each) do
        allow(Script).to receive(:running?).with('almanac').and_return(false)
        allow(DRSkill).to receive(:getxp).and_return(18)
        allow(DRSkill).to receive(:getrank).and_return(100)
      end

      it 'falls back to skill_with_lowest_mindstate' do
        skill_data = double('SkillData', name: 'Forging', exp: 1, rank: 50)
        allow(DRSkill).to receive(:list).and_return([skill_data])

        trainer = build_trainer(almanac_skills: ['Scholarship'])
        game_state = build_game_state

        trainer.send(:use_almanac, game_state)

        expect(DRC).to have_received(:bput).with('turn almanac to Forging', 'You turn', 'You attempt to turn')
      end
    end
  end
end

# ===================================================================
# TrainerProcess#select_ability -- the idle tick
#
# Most ticks have no training ability due: every ability is on cooldown
# or its skill is above the training target. select_ability then got nil
# back from #find, called #first on it (which only worked through the
# NilClass patch Lich loads in the game, and raised everywhere else), and stamped
# cooldown_timers[nil] = Time.now on every such tick. Nothing is due, so
# it now returns nil and leaves cooldown_timers alone.
# ===================================================================
RSpec.describe 'TrainerProcess#select_ability' do
  before(:each) { ct_setup }

  # Hunt trains Perception every 120 s; Perc trains Attunement every 60 s.
  def build_select_trainer
    tp = TrainerProcess.allocate
    {
      training_abilities: { 'Hunt' => 120, 'Perc' => 60 },
      skill_map: { 'Hunt' => 'Perception', 'Perc' => 'Attunement' },
      combat_training_abilities_target: 32,
      barb_buffs_inner_fire_threshold: 0,
      always_use_maneuvers: false
    }.each { |k, v| tp.instance_variable_set(:"@#{k}", v) }
    tp
  end

  def build_select_state(timers)
    instance_double(GameState, casting: false, danger: false, cooldown_timers: timers)
  end

  context 'when nothing is due' do
    # Hunt rested 10 s of its 120 s; Attunement is already above the target.
    let(:hunt_stamp) { Time.now - 10 }
    let(:timers) { { 'Hunt' => hunt_stamp } }

    before(:each) { DRSkill._set_xp('Attunement', 34) }

    it 'returns nil and records no cooldown' do
      result = build_select_trainer.send(:select_ability, build_select_state(timers))

      expect(result).to be_nil
      expect(timers).to eq('Hunt' => hunt_stamp)
    end

    it 'stays quiet over several idle ticks in a row' do
      trainer = build_select_trainer
      state = build_select_state(timers)

      3.times { expect(trainer.send(:select_ability, state)).to be_nil }

      expect(timers).to eq('Hunt' => hunt_stamp)
    end

    it 'sends no command when #execute runs the idle tick' do
      trainer = build_select_trainer
      allow(trainer).to receive(:waitrt?)
      allow(DRC).to receive(:bput)

      trainer.execute(build_select_state(timers))

      expect(DRC).not_to have_received(:bput)
      expect(timers).to eq('Hunt' => hunt_stamp)
    end
  end

  context 'when an ability is due' do
    it 'returns the first due ability and stamps only its cooldown' do
      timers = {}
      DRSkill._set_xp('Perception', 0)
      DRSkill._set_xp('Attunement', 0)

      result = build_select_trainer.send(:select_ability, build_select_state(timers))

      expect(result).to eq('Hunt')
      expect(timers.keys).to eq(['Hunt'])
      expect(timers['Hunt']).to be_within(2).of(Time.now)
    end

    it 'goes idle while that cooldown runs, then picks the ability again' do
      timers = {}
      DRSkill._set_xp('Perception', 0)
      DRSkill._set_xp('Attunement', 34)
      trainer = build_select_trainer
      state = build_select_state(timers)

      expect(trainer.send(:select_ability, state)).to eq('Hunt')
      first_stamp = timers['Hunt']

      expect(trainer.send(:select_ability, state)).to be_nil
      expect(timers).to eq('Hunt' => first_stamp)

      timers['Hunt'] = Time.now - 121
      expect(trainer.send(:select_ability, state)).to eq('Hunt')
      expect(timers['Hunt']).to be_within(2).of(Time.now)
      expect(timers.keys).to eq(['Hunt'])
    end
  end
end

# ===================================================================
# TrainerProcess -- Recall ability (DRRoom->Creature migration)
#
# The Recall ability now targets a LIVE hostile creature by id
# (recall #<id>) via Lich::DragonRealms::Creature.targets, instead of
# an arbitrary DRRoom noun from game_state.npcs. Driven through
# #execute with select_ability stubbed to 'Recall', the same way the
# dispatch fires at runtime.
# ===================================================================
RSpec.describe 'TrainerProcess#execute Recall' do
  before(:each) { ct_setup }

  def build_trainer
    trainer = TrainerProcess.allocate
    allow(trainer).to receive(:waitrt?)
    allow(trainer).to receive(:select_ability).and_return('Recall')
    trainer
  end

  it 'recalls the live hostile target by id, not by DRRoom noun' do
    allow(Lich::DragonRealms::Creature).to receive(:targets)
      .and_return([OpenStruct.new(id: 333, noun: 'goblin', name: 'a goblin')])
    allow(DRC).to receive(:bput)

    build_trainer.execute(instance_double(GameState, danger: false))

    expect(DRC).to have_received(:bput)
      .with('recall #333', 'Roundtime', 'You are far too occupied', 'You search your mind')
    expect(DRC).not_to have_received(:bput).with('recall goblin', any_args)
  end

  it 'issues no recall when there are no live targets' do
    allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([])
    allow(DRC).to receive(:bput)

    build_trainer.execute(instance_double(GameState, danger: false))

    expect(DRC).not_to have_received(:bput)
  end

  context 'with a player pet listed in ignored_npcs' do
    let(:pet) { Lich::DragonRealms::CreatureInstance.new(901, 'spawn', 'plague spawn') }
    let(:mob) { Lich::DragonRealms::CreatureInstance.new(333, 'goblin', 'a goblin') }

    def build_pet_trainer
      trainer = build_trainer
      trainer.instance_variable_set(:@ignored_npcs, ['plague spawn'])
      trainer
    end

    it 'recalls the first creature that is not ignored' do
      allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])
      allow(DRC).to receive(:bput)

      build_pet_trainer.execute(instance_double(GameState, danger: false))

      expect(DRC).to have_received(:bput)
        .with('recall #333', 'Roundtime', 'You are far too occupied', 'You search your mind')
      expect(DRC).not_to have_received(:bput).with('recall #901', any_args)
    end

    it 'issues no recall when the pet is the only target' do
      allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet])
      allow(DRC).to receive(:bput)

      build_pet_trainer.execute(instance_double(GameState, danger: false))

      expect(DRC).not_to have_received(:bput)
    end
  end
end

# ===================================================================
# TrainerProcess -- Favor Orb ability
#
# Favor Orb rubs the favor orb so it soaks up experience. Once the orb is
# full the game answers every rub with "...your sacrifice is properly
# prepared." and further rubs do nothing, so combat-trainer takes Favor Orb
# out of training_abilities for the run, with one message. The two replies
# that mean the orb still wants sacrifice (the ones checkfavors,
# coordinator and training-manager match) leave it in.
# ===================================================================
RSpec.describe 'TrainerProcess#execute Favor Orb' do
  before(:each) { ct_setup }

  # The game's reply to RUB MY KUNIYO ORB on a full orb, from a hunting log.
  let(:full_orb_reply) do
    'The Kuniyo orb feels warm to your touch and has a strong, steady glow.  ' \
      'The strange tugging sensation is gone, leading you to believe that your sacrifice is properly prepared.'
  end

  # A Kuniyo worshipper whose only other ability is Hunt, so select_ability
  # always has something to pick once Favor Orb is gone.
  def build_trainer(training_abilities)
    trainer = TrainerProcess.allocate
    trainer.instance_variable_set(:@favor_god, 'Kuniyo')
    trainer.instance_variable_set(:@training_abilities, training_abilities)
    trainer.instance_variable_set(:@skill_map, { 'Favor Orb' => 'Anything', 'Hunt' => 'Perception' })
    trainer.instance_variable_set(:@combat_training_abilities_target, 34)
    allow(trainer).to receive(:waitrt?)
    allow(DRSkill).to receive(:getxp).and_return(0)
    allow(DRC).to receive(:message)
    trainer
  end

  def idle_state
    instance_double(GameState, danger: false, casting: false, cooldown_timers: {}, retreating?: false)
  end

  include GameLineFeed

  it 'rubs the orb with bput and waits for one of the three rub replies' do
    trainer = build_trainer({ 'Favor Orb' => 0 })
    allow(trainer).to receive(:select_ability).and_return('Favor Orb')
    bput_replying('...the orb is not yet fully prepared.')

    trainer.execute(idle_state)

    expect(DRC).to have_received(:bput).with(
      'rub my Kuniyo orb',
      'not yet fully prepared', 'lacking in the type of sacrifice the orb requires', 'your sacrifice is properly prepared'
    )
  end

  it 'drops Favor Orb for the run with one message when the orb is full' do
    abilities = { 'Favor Orb' => 0, 'Hunt' => 0 }
    trainer = build_trainer(abilities)
    allow(trainer).to receive(:select_ability).and_return('Favor Orb')
    bput_replying(full_orb_reply)

    trainer.execute(idle_state)

    expect(abilities).to eq({ 'Hunt' => 0 })
    expect(DRC).to have_received(:message).once
    expect(DRC).to have_received(:message).with(/Kuniyo orb is full.*Favor Orb/)
  end

  it 'stops rubbing a full orb: the next pass trains Hunt instead' do
    trainer = build_trainer({ 'Favor Orb' => 0, 'Hunt' => 0 })
    sent = bput_replying(full_orb_reply, 'You take note of 2 creatures')
    state = idle_state

    3.times { trainer.execute(state) }

    expect(sent).to eq(['rub my Kuniyo orb', 'hunt', 'hunt'])
    expect(DRC).to have_received(:message).once
  end

  # Only the fragments checkfavors matches are known for the two not-full
  # replies, so these lines wrap each fragment in filler.
  [
    ['the orb is not yet full', '...the orb is not yet fully prepared.'],
    ['the orb lacks the right sacrifice', '...it is lacking in the type of sacrifice the orb requires.'],
    ['the rub gets no known reply (bput timeout)', 'Roundtime: 2 sec.']
  ].each do |condition, reply|
    it "keeps Favor Orb and says nothing when #{condition}" do
      abilities = { 'Favor Orb' => 0, 'Hunt' => 0 }
      trainer = build_trainer(abilities)
      allow(trainer).to receive(:select_ability).and_return('Favor Orb')
      bput_replying(reply)

      trainer.execute(idle_state)

      expect(abilities).to eq({ 'Favor Orb' => 0, 'Hunt' => 0 })
      expect(DRC).not_to have_received(:message)
    end
  end
end

# ===================================================================
# Summoned-weapon-aware store/restore (Issue 1 regression)
#
# A moon mage (or warrior mage) trains with a SUMMONED weapon whose
# configured name is the spell noun ("moonblade" / "moonstaff" / an
# elemental weapon), which is NOT a gear-list item. Routines that stow
# then re-wield the weapon around an interruption (astrology telescope,
# a sorcery-boosted cast, a cleric ritual) used the raw EquipmentManager
# path, which can never match the summoned name: it printed
#   "EquipmentManager: Failed to match a weapon for moonblade:<skill>"
# and left the blade stuck in hand (blocking the telescope) or the
# character unarmed after re-wield returned false.
#
# GameState#stow_or_store_weapon and #restore_weapon route summoned
# weapons through wear/break + re-hold/reshape instead, matching what
# SetupProcess#check_weapon already does on a weapon switch. Non-summoned
# weapons fall through to the identical EquipmentManager calls as before.
# ===================================================================
RSpec.describe 'GameState summoned-weapon store/restore' do
  before(:each) { ct_setup }

  # Real GameState (allocate) with just the fields the two helpers touch.
  # summoned membership is keyed on the weapon SKILL, so weapon_name is free
  # to be the (non-gear) summoned noun.
  def build_weapon_state(weapon_skill:, weapon_name:, summoned_weapons:, equipment_manager: nil)
    gs = GameState.allocate
    gs.instance_variable_set(:@current_weapon_skill, weapon_skill)
    gs.instance_variable_set(:@weapons_to_train, { weapon_skill => weapon_name })
    gs.instance_variable_set(:@summoned_weapons, summoned_weapons)
    gs.instance_variable_set(:@equipment_manager, equipment_manager || double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil))
    gs.instance_variable_set(:@summoned_weapons_adjective, nil)
    gs.instance_variable_set(:@summoned_weapons_element, nil)
    gs.instance_variable_set(:@summoned_weapons_ingot, nil)
    gs
  end

  describe '#stow_or_store_weapon' do
    it 'wears (not stows) a moon mage summoned weapon to free the hand' do
      DRStats.guild = 'Moon Mage'
      em = double('EquipmentManager')
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      expect(DRCMM).to receive(:wear_moon_weapon?)
      expect(em).not_to receive(:stow_weapon)
      expect(DRCS).not_to receive(:break_summoned_weapon)
      gs.stow_or_store_weapon
    end

    it 'breaks a warrior mage summoned weapon by its configured name' do
      DRStats.guild = 'Warrior Mage'
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'fiery sword',
                              summoned_weapons: [{ 'name' => 'Large Edged' }])
      expect(DRCS).to receive(:break_summoned_weapon).with('fiery sword')
      expect(DRCMM).not_to receive(:wear_moon_weapon?)
      gs.stow_or_store_weapon
    end

    it 'stows a normal gear weapon via EquipmentManager' do
      DRStats.guild = 'Barbarian'
      em = double('EquipmentManager')
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'war sword',
                              summoned_weapons: [], equipment_manager: em)
      expect(em).to receive(:stow_weapon).with('war sword')
      gs.stow_or_store_weapon
    end

    # boundary: summoned membership is by SKILL, not by the weapon's noun
    it 'treats the weapon as summoned based on skill even when the name looks mundane' do
      DRStats.guild = 'Moon Mage'
      gs = build_weapon_state(weapon_skill: 'Small Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Small Edged' }])
      expect(DRCMM).to receive(:wear_moon_weapon?)
      gs.stow_or_store_weapon
    end

    # boundary: a nil weapon_skill is not a summoned skill -> normal stow, no crash
    it 'handles a nil weapon_skill without raising (normal stow path)' do
      em = double('EquipmentManager')
      gs = build_weapon_state(weapon_skill: nil, weapon_name: nil,
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      expect(em).to receive(:stow_weapon).with(nil)
      expect { gs.stow_or_store_weapon }.not_to raise_error
    end

    # adversarial: a summoned weapon under a non-moon, non-warrior-mage guild
    # (a misconfiguration) falls into the break branch -- documents the
    # else = break disposition rather than silently stowing to the gear list.
    it 'breaks a summoned weapon for a non-moon, non-warrior-mage guild' do
      DRStats.guild = 'Ranger'
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'summoned thing',
                              summoned_weapons: [{ 'name' => 'Large Edged' }])
      expect(DRCS).to receive(:break_summoned_weapon).with('summoned thing')
      gs.stow_or_store_weapon
    end
  end

  describe '#restore_weapon' do
    it 're-holds and reshapes a summoned weapon instead of gear-matching it' do
      DRStats.guild = 'Moon Mage'
      em = double('EquipmentManager')
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      expect(gs).to receive(:prepare_summoned_weapon).with(false)
      expect(em).not_to receive(:wield_weapon?)
      gs.restore_weapon
    end

    # THE core regression: a summoned moonblade must never reach EquipmentManager
    # (that raw path is what printed "Failed to match a weapon for moonblade:<skill>").
    it 'never calls EquipmentManager#wield_weapon? for a summoned moonblade' do
      DRStats.guild = 'Moon Mage'
      em = double('EquipmentManager') # strict: any wield_weapon? call fails the example
      gs = build_weapon_state(weapon_skill: 'Small Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Small Edged' }], equipment_manager: em)
      allow(gs).to receive(:prepare_summoned_weapon)
      expect(em).not_to receive(:wield_weapon?)
      gs.restore_weapon
    end

    it 'wields a normal gear weapon via EquipmentManager with name and skill' do
      DRStats.guild = 'Barbarian'
      em = double('EquipmentManager', wield_weapon?: true)
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'war sword',
                              summoned_weapons: [], equipment_manager: em)
      expect(em).to receive(:wield_weapon?).with('war sword', 'Large Edged')
      expect(gs).not_to receive(:prepare_summoned_weapon)
      gs.restore_weapon
    end

    it 'handles a nil weapon_skill without raising (normal wield path)' do
      em = double('EquipmentManager', wield_weapon?: nil)
      gs = build_weapon_state(weapon_skill: nil, weapon_name: nil,
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      expect { gs.restore_weapon }.not_to raise_error
    end

    # integration: the REAL prepare_summoned_weapon runs (DRCS/DRCMM no-ops) and
    # must issue no EquipmentManager calls at all.
    it 'real prepare_summoned_weapon path issues no EquipmentManager calls' do
      DRStats.guild = 'Moon Mage'
      UserVars._set_moons({ 'visible' => ['Katamba'] })
      em = double('EquipmentManager') # strict: no stow_weapon / wield_weapon? allowed
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      expect { gs.restore_weapon }.not_to raise_error
    end
  end

  describe 'store then restore round trip' do
    it 'moon mage wears then re-holds, never touching the gear list' do
      DRStats.guild = 'Moon Mage'
      em = double('EquipmentManager') # strict: neither stow_weapon nor wield_weapon? allowed
      gs = build_weapon_state(weapon_skill: 'Large Edged', weapon_name: 'moonblade',
                              summoned_weapons: [{ 'name' => 'Large Edged' }], equipment_manager: em)
      allow(gs).to receive(:prepare_summoned_weapon)
      expect(DRCMM).to receive(:wear_moon_weapon?)
      gs.stow_or_store_weapon
      gs.restore_weapon
      expect(gs).to have_received(:prepare_summoned_weapon).with(false)
    end
  end

  # -----------------------------------------------------------------
  # #appraise -- targets live creatures by id (Creature migration)
  #
  # appraise now walks Lich::DragonRealms::Creature.targets (live +
  # hostile) and issues `app #<id> <modifier>`, keying the "already
  # appraised" memory (@no_app) on the creature id instead of the noun.
  # Verify the id-based command, the id-keyed dedup, and the rank gate.
  # -----------------------------------------------------------------
  describe '#appraise' do
    def build_appraiser(no_app: [], ignored_npcs: nil)
      trainer = TrainerProcess.allocate
      trainer.instance_variable_set(:@no_app, no_app)
      trainer.instance_variable_set(:@ignored_npcs, ignored_npcs) unless ignored_npcs.nil?
      trainer
    end

    def appraise_state(retreating: false)
      instance_double(GameState, retreating?: retreating)
    end

    before(:each) do
      allow(DRSkill).to receive(:getrank).with('Appraisal').and_return(100)
    end

    it 'issues `app #<id>` for the live creature, not `app <noun>`' do
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 444, noun: 'troll', name: 'a troll')])
      allow(DRC).to receive(:bput).and_return('Perhaps that')

      build_appraiser.send(:appraise, appraise_state, 'value')

      expect(DRC).to have_received(:bput).with('app #444 value', any_args)
      expect(DRC).not_to have_received(:bput).with('app troll value', any_args)
    end

    it 'records the id on a `Perhaps that` response and skips it next call' do
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 444, noun: 'troll', name: 'a troll')])
      allow(DRC).to receive(:bput).and_return('Perhaps that')

      trainer = build_appraiser
      trainer.send(:appraise, appraise_state, 'value')
      expect(trainer.instance_variable_get(:@no_app)).to eq([444])

      # Only the one live target remains and it is already appraised -> no bput.
      trainer.send(:appraise, appraise_state, 'value')
      expect(DRC).to have_received(:bput).once
    end

    it 'appraises the next live target when the first id is already recorded' do
      targets = [
        OpenStruct.new(id: 444, noun: 'troll', name: 'a troll'),
        OpenStruct.new(id: 555, noun: 'ogre', name: 'an ogre')
      ]
      allow(Lich::DragonRealms::Creature).to receive(:targets).and_return(targets)
      allow(DRC).to receive(:bput).and_return('Perhaps that')

      build_appraiser(no_app: [444]).send(:appraise, appraise_state, 'value')

      expect(DRC).to have_received(:bput).with('app #555 value', any_args)
    end

    it 'does not appraise when Appraisal rank is below 76' do
      allow(DRSkill).to receive(:getrank).with('Appraisal').and_return(75)
      allow(Lich::DragonRealms::Creature).to receive(:targets)
        .and_return([OpenStruct.new(id: 444, noun: 'troll', name: 'a troll')])
      allow(DRC).to receive(:bput)

      build_appraiser.send(:appraise, appraise_state, 'value')

      expect(DRC).not_to have_received(:bput)
    end

    # A player's pet is in Creature.targets but never teaches Appraisal; in
    # Mahtra's logs a plague spawn led the target list and took 80% of the
    # single-target appraisals. ignored_npcs is where pets are listed.
    context 'with ignored_npcs' do
      let(:pet) { Lich::DragonRealms::CreatureInstance.new(901, 'spawn', 'plague spawn') }
      let(:mob) { Lich::DragonRealms::CreatureInstance.new(902, 'blademaster', "Adan'f blademaster") }

      before(:each) do
        allow(DRC).to receive(:bput).and_return('Taking stock of')
      end

      it 'skips a creature an entry names by full name and appraises the next one' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        build_appraiser(ignored_npcs: ['plague spawn']).send(:appraise, appraise_state, 'quick')

        expect(DRC).to have_received(:bput).with('app #902 quick', any_args)
        expect(DRC).not_to have_received(:bput).with('app #901 quick', any_args)
      end

      it 'skips a creature an entry names by its noun' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        build_appraiser(ignored_npcs: ['spawn']).send(:appraise, appraise_state, 'quick')

        expect(DRC).to have_received(:bput).once
        expect(DRC).to have_received(:bput).with('app #902 quick', any_args)
      end

      it 'matches entries case-insensitively and ignores a leading article' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        build_appraiser(ignored_npcs: ['A Plague Spawn']).send(:appraise, appraise_state, 'quick')

        expect(DRC).to have_received(:bput).with('app #902 quick', any_args)
      end

      it 'does not appraise at all when every target is ignored' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet])

        build_appraiser(ignored_npcs: ['plague spawn']).send(:appraise, appraise_state, 'quick')

        expect(DRC).not_to have_received(:bput)
      end

      it 'does not let a one-word entry match a non-noun word of the name' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        build_appraiser(ignored_npcs: ['plague']).send(:appraise, appraise_state, 'quick')

        expect(DRC).to have_received(:bput).with('app #901 quick', any_args)
      end

      it 'keeps the ignore and @no_app skips independent' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])

        build_appraiser(no_app: [902], ignored_npcs: ['plague spawn']).send(:appraise, appraise_state, 'quick')

        expect(DRC).not_to have_received(:bput)
      end

      it 'treats a nil ignored_npcs setting as an empty list' do
        allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])
        trainer = build_appraiser
        trainer.instance_variable_set(:@ignored_npcs, nil)

        trainer.send(:appraise, appraise_state, 'quick')

        expect(DRC).to have_received(:bput).with('app #901 quick', any_args)
      end
    end
  end
end

# CTTargets: the one ignore filter ManipulateProcess and TrainerProcess share.
RSpec.describe CTTargets do
  let(:pet) { Lich::DragonRealms::CreatureInstance.new(901, 'spawn', 'plague spawn') }
  let(:mob) { Lich::DragonRealms::CreatureInstance.new(902, 'moradu', 'jeol moradu') }

  before(:each) do
    allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([pet, mob])
  end

  it 'returns every target, in order, when nothing is ignored' do
    expect(CTTargets.unignored([])).to eq([pet, mob])
    expect(CTTargets.unignored(nil)).to eq([pet, mob])
  end

  it 'drops targets named by full name or by noun' do
    expect(CTTargets.unignored(['plague spawn'])).to eq([mob])
    expect(CTTargets.unignored(['moradu'])).to eq([pet])
    expect(CTTargets.unignored(%w[spawn moradu])).to eq([])
  end

  it 'drops a legacy-stream target by its derived noun, which #matches? does not use' do
    legacy = Lich::DragonRealms::CreatureInstance.new(903, 'spawn', 'plague spawn', noun_from_server: false)
    allow(Lich::DragonRealms::Creature).to receive(:targets).and_return([legacy, mob])

    expect(legacy.matches?('spawn')).to be(false)
    expect(CTTargets.unignored(['spawn'])).to eq([mob])
  end

  it 'does not mutate the ignore list or the target list' do
    ignored = ['plague spawn'].freeze
    targets = [pet, mob].freeze
    allow(Lich::DragonRealms::Creature).to receive(:targets).and_return(targets)

    expect { CTTargets.unignored(ignored) }.not_to raise_error
    expect(targets).to eq([pet, mob])
  end

  it 'backs ManipulateProcess#manipulable_targets' do
    mp = ManipulateProcess.allocate
    mp.instance_variable_set(:@ignored_npcs, ['plague spawn'])

    expect(mp.send(:manipulable_targets)).to eq([mob])
  end
end

# CTTargets and creatures whose name has not arrived yet. <crtrStatus>
# registers a creature by id first, with no noun and no name; the name comes
# later from the room objects or assess. Until then no ignored_npcs entry can
# match it, so an ignored summon (an Empath's Guardian Spirit 'alfar warrior'
# carries hostile="1", like an ordinary creature) would pass the filter.
RSpec.describe 'CTTargets.unignored with a name-less creature' do
  let(:warrior) { Lich::DragonRealms::CreatureInstance.new(41_853_452, nil, nil, noun_from_server: false) }
  let(:mob) { Lich::DragonRealms::CreatureInstance.new(902, 'moradu', 'jeol moradu') }

  before(:each) { ct_setup }

  # The linked room-objs name landing on the id, as lich-5's
  # CreatureInstance#apply_room_name does with a server noun.
  def name_arrives(creature, noun, name)
    creature.instance_variable_set(:@noun, noun)
    creature.instance_variable_set(:@name, name)
    creature.instance_variable_set(:@noun_from_server, true)
  end

  it 'never returns a creature registered by id before its name arrived' do
    Lich::DragonRealms::Creature._set_room([warrior, mob])

    expect(CTTargets.unignored([])).to eq([mob])
    expect(CTTargets.unignored(['alfar warrior'])).to eq([mob])
  end

  it 'never returns a creature whose name is blank, even with a server noun' do
    blank = Lich::DragonRealms::CreatureInstance.new(905, 'warrior', '')
    spaces = Lich::DragonRealms::CreatureInstance.new(906, 'warrior', '   ')
    Lich::DragonRealms::Creature._set_room([blank, spaces, mob])

    expect(CTTargets.unignored(['alfar warrior'])).to eq([mob])
  end

  it 'returns nothing when every target is still name-less' do
    Lich::DragonRealms::Creature._set_room([warrior])

    expect(CTTargets.unignored(nil)).to eq([])
  end

  it 'keeps the Guardian Spirit out once its name arrives and it is ignored' do
    Lich::DragonRealms::Creature._set_room([warrior, mob])
    name_arrives(warrior, 'warrior', 'trim alfar warrior')

    expect(CTTargets.unignored(['alfar warrior'])).to eq([mob])
  end

  it 'returns the creature once its name arrives and nothing ignores it' do
    Lich::DragonRealms::Creature._set_room([warrior, mob])
    name_arrives(warrior, 'warrior', 'trim alfar warrior')

    expect(CTTargets.unignored([])).to eq([warrior, mob])
  end

  it 'keeps a name-less creature out of ManipulateProcess#manipulable_targets' do
    Lich::DragonRealms::Creature._set_room([warrior, mob])
    mp = ManipulateProcess.allocate
    mp.instance_variable_set(:@ignored_npcs, ['alfar warrior'])

    expect(mp.send(:manipulable_targets)).to eq([mob])
  end
end

# The ignored_npcs list profiles/base.yaml ships, against an Empath's
# Guardian Spirit. The spirit is an 'alfar warrior' whose <crtrStatus> carries
# hostile="1", like an ordinary creature's, so only an ignored_npcs entry
# keeps a character that uses the shipped default from attacking or
# manipulating its own (or another player's) spirit. The entry is the phrase
# 'alfar warrior', never the bare noun: an Adan'f blood warrior is a real
# hunting creature with the same noun.
RSpec.describe "profiles/base.yaml's ignored_npcs and the Guardian Spirit" do
  before(:each) { ct_setup }

  # Guardian Spirit looks seen in room descriptions, e.g. Nelis 2026-10-01:
  # "You also see an adult wyvern, an adult wyvern, a lean alfar warrior and
  # an adult wyvern."
  let(:guardian) { Lich::DragonRealms::CreatureInstance.new(41_853_452, 'warrior', 'lean alfar warrior') }
  let(:other_guardian) { Lich::DragonRealms::CreatureInstance.new(90_304_631, 'warrior', 'tranquil alfar warrior') }
  let(:wyvern) { Lich::DragonRealms::CreatureInstance.new(41_853_460, 'wyvern', 'adult wyvern') }
  # Emeshest 2026-09-30: "You also see ..., an Adan'f blood warrior, ..."
  let(:blood_warrior) { Lich::DragonRealms::CreatureInstance.new(77_120_031, 'warrior', "Adan'f blood warrior") }

  # The settings Lich hands combat-trainer for a character whose yaml does
  # not set ignored_npcs: profiles/base.yaml with the unset keys filled from
  # base-empty.yaml's empty_values.
  def default_profile_settings
    profiles = File.join(__dir__, '..', 'profiles')
    settings = YAML.unsafe_load_file(File.join(profiles, 'base.yaml'))
    YAML.unsafe_load_file(File.join(profiles, 'base-empty.yaml'))['empty_values'].each do |key, value|
      settings[key] = value if settings[key].nil?
    end
    OpenStruct.new(settings)
  end

  it 'leaves the Guardian Spirit out of the targets' do
    Lich::DragonRealms::Creature._set_room([wyvern, guardian, other_guardian])

    expect(CTTargets.unignored(default_profile_settings.ignored_npcs)).to eq([wyvern])
  end

  it "still targets an Adan'f blood warrior, which shares the noun warrior" do
    Lich::DragonRealms::Creature._set_room([blood_warrior, guardian])

    expect(CTTargets.unignored(default_profile_settings.ignored_npcs)).to eq([blood_warrior])
  end

  it 'keeps the Guardian Spirit out of ManipulateProcess targets' do
    Lich::DragonRealms::Creature._set_room([guardian, wyvern])
    process = ManipulateProcess.new(default_profile_settings)

    expect(process.send(:manipulable_targets)).to eq([wyvern])
  end
end

# data/base-help.yaml feeds the settings help. Its ignored_npcs entry must
# name every script that reads the setting, and only those, so the help
# stays true when a script starts or stops reading it.
RSpec.describe "data/base-help.yaml's ignored_npcs entry" do
  let(:repo_root) { File.join(__dir__, '..') }
  let(:help_entry) { YAML.unsafe_load_file(File.join(repo_root, 'data', 'base-help.yaml'))['ignored_npcs'] }

  # Script names whose source reads the ignored_npcs setting.
  def scripts_reading_ignored_npcs
    Dir.glob(File.join(repo_root, '*.lic'))
       .select { |path| File.read(path).match?(/\bsettings\.ignored_npcs\b/) }
       .map { |path| File.basename(path, '.lic') }
       .sort
  end

  it 'lists exactly the scripts that read the setting' do
    expect(help_entry['referenced_by'].sort).to eq(scripts_reading_ignored_npcs)
  end

  it 'describes the use for each script it lists' do
    expect(help_entry['specific_descriptions'].keys.sort).to eq(help_entry['referenced_by'].sort)
  end

  it 'gives the Guardian Spirit phrase as an example' do
    expect(help_entry['example']).to include('alfar warrior')
  end
end

# ===================================================================
# TrainerProcess#check_heavens (Issue 1 -- astrology)
#
# Astrology needs a free hand for the telescope. For a moon mage the
# weapon is a summoned moonblade; the old code stowed/re-wielded it via
# EquipmentManager, which could not match "moonblade" -- so the blade was
# never freed (telescope failed) and re-wield spammed the match error.
# check_heavens now uses the summoned-aware store/restore seam.
# ===================================================================
RSpec.describe 'TrainerProcess#check_heavens' do
  before(:each) { ct_setup }

  def build_heavens_trainer(have_telescope: true, equipment_manager: nil)
    tp = TrainerProcess.allocate
    tp.instance_variable_set(:@have_telescope, have_telescope)
    tp.instance_variable_set(:@telescope_name, 'telescope')
    tp.instance_variable_set(:@telescope_storage, 'case')
    tp.instance_variable_set(:@equipment_manager, equipment_manager) if equipment_manager
    tp
  end

  it 'stows via the summoned-aware seam before observing and restores after' do
    tp = build_heavens_trainer
    allow(tp).to receive(:determine_time)
    allow(DRCMM).to receive(:get_telescope?).and_return(true)
    gs = instance_double(GameState)
    expect(gs).to receive(:stow_or_store_weapon).ordered
    expect(gs).to receive(:restore_weapon).ordered
    tp.send(:check_heavens, gs)
  end

  it 'observes the sky when a telescope is retrieved' do
    tp = build_heavens_trainer(have_telescope: true)
    allow(DRCMM).to receive(:get_telescope?).and_return(true)
    gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
    expect(tp).to receive(:determine_time)
    tp.send(:check_heavens, gs)
  end

  it 'skips observing but still restores the weapon when the telescope cannot be retrieved' do
    tp = build_heavens_trainer(have_telescope: true)
    allow(DRCMM).to receive(:get_telescope?).and_return(false)
    gs = instance_double(GameState)
    expect(gs).to receive(:stow_or_store_weapon)
    expect(tp).not_to receive(:determine_time)
    expect(gs).to receive(:restore_weapon)
    tp.send(:check_heavens, gs)
  end

  it 'observes without a telescope check when have_telescope is false' do
    tp = build_heavens_trainer(have_telescope: false)
    gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
    expect(DRCMM).not_to receive(:get_telescope?)
    expect(tp).to receive(:determine_time)
    tp.send(:check_heavens, gs)
  end

  # Regression: check_heavens must not touch EquipmentManager directly anymore.
  it 'never calls EquipmentManager directly (summoned weapons stay off the gear path)' do
    em = double('EquipmentManager') # strict: any call fails the example
    tp = build_heavens_trainer(have_telescope: true, equipment_manager: em)
    allow(tp).to receive(:determine_time)
    allow(DRCMM).to receive(:get_telescope?).and_return(true)
    gs = instance_double(GameState, stow_or_store_weapon: nil, restore_weapon: nil)
    expect { tp.send(:check_heavens, gs) }.not_to raise_error
  end

  describe '#determine_time' do
    include GameLineFeed

    def centers_after(*lines)
      tp = build_heavens_trainer
      allow(tp).to receive(:center)
      bput_replying(*lines)
      tp.send(:determine_time)
      tp
    end

    # Replies as the game words them (from game logs).
    {
      'It is currently fall and it is dawn.'                => 'elanthian sun',
      'It is currently fall and it is mid-morning.'         => 'elanthian sun',
      'It is currently fall and it is midday.'              => 'elanthian sun',
      'It is currently fall and it is early afternoon.'     => 'elanthian sun',
      'It is currently fall and it is dusk.'                => 'elanthian sun',
      'It is currently fall and it is sunset.'              => 'heart',
      'It is currently fall and it is late evening.'        => 'heart',
      'It is currently fall and it is night.'               => 'heart',
      'It is currently fall and it is approaching sunrise.' => 'heart'
    }.each do |reply, target|
      it "centers on the #{target} for \"#{reply}\"" do
        expect(centers_after(reply)).to have_received(:center).with(target)
      end
    end

    it 'ignores time words in other players\' lines before the reply' do
      spoofs = ['[General][Mallory] "good morning all"', 'Mallory says, "see you tonight"', 'Mallory whispers, "noon tomorrow?"']
      expect(centers_after(*spoofs, 'It is currently fall and it is night.')).to have_received(:center).with('heart').once
      expect(centers_after(*spoofs.rotate, 'It is currently fall and it is mid-morning.')).to have_received(:center).with('elanthian sun').once
    end
  end
end

# ===================================================================
# TrainerProcess#meraud_commune (Issue 7539)
#
# A sub-300 Theurgy character could only commune in an empty room, so
# the Meraud commune -- and last_rites, which only fires once the
# commune sets game_state.blessed_room -- effectively never fired
# during a hunt (the room rarely clears of npcs). It now retreats out
# of melee first, the way #pray_mat does, and communes with npcs present.
# ===================================================================
RSpec.describe 'TrainerProcess#meraud_commune' do
  before(:each) { ct_setup }

  def build_meraud_trainer(**overrides)
    tp = TrainerProcess.allocate
    defaults = {
      equipment_manager: double('EquipmentManager', stow_weapon: nil, wield_weapon?: true),
      theurgy_supply_container: 'sack',
      water_holder: 'chalice',
      flint_lighter: 'flint',
      training_abilities: { 'Meraud' => 3900 }
    }
    defaults.merge(overrides).each { |k, v| tp.instance_variable_set(:"@#{k}", v) }
    tp
  end

  def build_meraud_state(**attrs)
    defaults = {
      aimed_skill?: false,
      npcs: ['an elder razortusk boar'],
      weapon_name: 'liscis',
      weapon_skill: 'Large Edged',
      cooldown_timers: {}
    }
    state = instance_double(GameState, defaults.merge(attrs))
    allow(state).to receive(:blessed_room=)
    state
  end

  before(:each) do
    allow(DRC).to receive(:retreat)
    allow(DRC).to receive(:bput)
    allow(DRC).to receive(:bput).with('commune sense', any_args).and_return('roundtime')
  end

  it 'retreats past mobs and communes for a hunter (regression: was empty-room-only)' do
    trainer = build_meraud_trainer
    state = build_meraud_state

    trainer.send(:meraud_commune, state)

    expect(DRC).to have_received(:retreat)
    expect(DRC).to have_received(:bput).with('commune meraud', any_args)
    expect(state).to have_received(:blessed_room=).with(true)
  end

  it 'does not retreat when the room is already empty' do
    trainer = build_meraud_trainer
    state = build_meraud_state(npcs: [])

    trainer.send(:meraud_commune, state)

    expect(DRC).not_to have_received(:retreat)
    expect(DRC).to have_received(:bput).with('commune meraud', any_args)
  end

  it 'skips entirely when training an aimed weapon skill' do
    trainer = build_meraud_trainer
    state = build_meraud_state(aimed_skill?: true)

    trainer.send(:meraud_commune, state)

    expect(DRC).not_to have_received(:retreat)
    expect(DRC).not_to have_received(:bput).with('commune meraud', any_args)
    expect(state.cooldown_timers).to have_key('Meraud')
  end

  it 'skips the ritual and just marks the room blessed when already a vessel' do
    trainer = build_meraud_trainer
    state = build_meraud_state
    allow(DRC).to receive(:bput).with('commune sense', any_args).and_return('Meraud')

    trainer.send(:meraud_commune, state)

    expect(DRC).not_to have_received(:retreat)
    expect(DRC).not_to have_received(:bput).with('commune meraud', any_args)
    expect(state).to have_received(:blessed_room=).with(true)
  end
end

# ===========================================================================
# CombatTrainer plugin system -- registry + hook dispatch
# ===========================================================================
# These stub plugins stand in for real combat-trainer plugins. Each is
# deliberately tiny so the behavior under test is obvious at the call site
# (DAMP), and each records its invocations so tests can assert exactly which
# plugins were polled and with what arguments.

# Records every hook invocation and returns a preconfigured value.
class RecordingPlugin
  attr_reader :calls

  def initialize(return_value: nil)
    @return_value = return_value
    @calls = []
  end

  def warhorn_cooldown_active?(room_id:)
    @calls << [:warhorn_cooldown_active?, { room_id: room_id }]
    @return_value
  end

  def warhorn_applied(room_id:, type:)
    @calls << [:warhorn_applied, { room_id: room_id, type: type }]
    @return_value
  end

  def combat_tick(trainer, game_state, counter:)
    @calls << [:combat_tick, [trainer, game_state], { counter: counter }]
    @return_value
  end

  # Used only to prove method_missing forwarding through CombatTrainer.
  def custom_command(arg)
    @calls << [:custom_command, [arg]]
    "handled:#{arg}"
  end
end

# Raises whenever a hook is called, to prove dispatch isolates plugin errors.
class ExplodingPlugin
  def warhorn_cooldown_active?(room_id:)
    raise "boom for #{room_id}"
  end

  def warhorn_applied(room_id:, type:)
    raise "boom applying #{type} in #{room_id}"
  end

  def combat_tick(_trainer, _game_state, counter:)
    raise "boom on tick #{counter}"
  end
end

# Raises NotImplementedError, the idiomatic "hook not written yet" raise. It is
# a ScriptError, not a StandardError, so a bare rescue does not catch it.
class UnfinishedPlugin
  def warhorn_cooldown_active?(room_id:)
    raise NotImplementedError, "warhorn_cooldown_active? not done (room #{room_id})"
  end

  def warhorn_applied(room_id:, type:)
    raise NotImplementedError, "warhorn_applied not done (#{type} in #{room_id})"
  end

  def combat_tick(_trainer, _game_state, counter:)
    raise NotImplementedError, "combat_tick not done (tick #{counter})"
  end
end

# Raises LoadError, as a hook does when it lazily requires a missing gem. It is
# a ScriptError too, but not a NotImplementedError.
class MissingGemPlugin
  def warhorn_cooldown_active?(room_id:)
    raise LoadError, "cannot load such file -- redis (room #{room_id})"
  end

  def warhorn_applied(room_id:, type:)
    raise LoadError, "cannot load such file -- redis (#{type} in #{room_id})"
  end
end

# Recurses without end, as a buggy hook does. SystemStackError is neither a
# StandardError nor a ScriptError, so it needs its own rescue.
class RecursingPlugin
  def warhorn_cooldown_active?(room_id:)
    warhorn_cooldown_active?(room_id: room_id)
  end

  def warhorn_applied(room_id:, type:)
    warhorn_applied(room_id: room_id, type: type)
  end
end

# Implements no hooks at all, to prove respond_to? gating skips it cleanly.
class InertPlugin
end

RSpec.describe CombatTrainer do
  before(:each) do
    CombatTrainer.registered_plugins.clear
    # The once-per-plugin-and-hook print guard is class-level state; reset it so
    # no example depends on which plugins an earlier example made raise.
    CombatTrainer.instance_variable_get(:@reported_hook_errors).clear
  end

  after(:each) do
    CombatTrainer.registered_plugins.clear
    $debug_mode_ct = nil
  end

  describe '.register_plugin' do
    it 'accumulates plugins in registration order' do
      first = RecordingPlugin.new
      second = RecordingPlugin.new

      CombatTrainer.register_plugin(first)
      CombatTrainer.register_plugin(second)

      expect(CombatTrainer.registered_plugins).to eq([first, second])
    end
  end

  describe '.fire_hook (decision dispatch)' do
    it 'returns nil when no plugins are registered' do
      expect(CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 5)).to be_nil
    end

    it 'returns nil when registered plugins do not implement the hook' do
      CombatTrainer.register_plugin(InertPlugin.new)

      expect(CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 5)).to be_nil
    end

    it 'returns the first non-nil result and stops polling later plugins' do
      first = RecordingPlugin.new(return_value: nil)
      second = RecordingPlugin.new(return_value: true)
      third = RecordingPlugin.new(return_value: false)
      [first, second, third].each { |plugin| CombatTrainer.register_plugin(plugin) }

      result = CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 7)

      expect(result).to eq(true)
      expect(third.calls).to be_empty
    end

    it 'treats a false return as a real answer (does not fall through)' do
      answering = RecordingPlugin.new(return_value: false)
      later = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(answering)
      CombatTrainer.register_plugin(later)

      expect(CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 1)).to eq(false)
      expect(later.calls).to be_empty
    end

    it 'skips a plugin that raises and uses the next plugin answer' do
      responder = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(ExplodingPlugin.new)
      CombatTrainer.register_plugin(responder)

      result = nil
      expect { result = CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 9) }.not_to raise_error
      expect(result).to eq(true)
    end

    it 'skips a plugin that raises NotImplementedError (a ScriptError) and uses the next plugin answer' do
      responder = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(UnfinishedPlugin.new)
      CombatTrainer.register_plugin(responder)

      result = nil
      expect { result = CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 9) }.not_to raise_error
      expect(result).to eq(true)
      expect(responder.calls).to eq([[:warhorn_cooldown_active?, { room_id: 9 }]])
    end

    it 'returns nil (the built-in default) when the only plugin raises NotImplementedError' do
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      expect(CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 9)).to be_nil
    end

    it 'echoes a NotImplementedError under $debug_mode_ct, as it does a StandardError' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 4)

      expect(displayed_messages).to include('Plugin UnfinishedPlugin error in warhorn_cooldown_active?: warhorn_cooldown_active? not done (room 4)')
    end

    it 'echoes every repeat of the same ScriptError under $debug_mode_ct (the once-guard applies only without debug)' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 1)
      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 2)

      expect(displayed_messages).to eq(
        [
          'Plugin UnfinishedPlugin error in warhorn_cooldown_active?: warhorn_cooldown_active? not done (room 1)',
          'Plugin UnfinishedPlugin error in warhorn_cooldown_active?: warhorn_cooldown_active? not done (room 2)'
        ]
      )
    end

    it 'skips a plugin that raises LoadError (a ScriptError, not a NotImplementedError) and uses the next plugin answer' do
      responder = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(MissingGemPlugin.new)
      CombatTrainer.register_plugin(responder)

      result = nil
      expect { result = CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 5) }.not_to raise_error
      expect(result).to eq(true)
      expect(responder.calls).to eq([[:warhorn_cooldown_active?, { room_id: 5 }]])
    end

    it 'prints the first ScriptError from a plugin hook without $debug_mode_ct, once per plugin and hook' do
      plugin = UnfinishedPlugin.new
      CombatTrainer.register_plugin(plugin)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 1)
      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 2)
      CombatTrainer.notify_hook(:warhorn_applied, room_id: 3, type: 'egg')

      expect(displayed_messages).to eq(
        [
          'Plugin UnfinishedPlugin raised NotImplementedError in warhorn_cooldown_active?: ' \
          'warhorn_cooldown_active? not done (room 1) (hook skipped; later errors from it print only under $debug_mode_ct)',
          'Plugin UnfinishedPlugin raised NotImplementedError in warhorn_applied: ' \
          'warhorn_applied not done (egg in 3) (hook skipped; later errors from it print only under $debug_mode_ct)'
        ]
      )
    end

    it 'tracks the once-only print per plugin instance: two instances raising in one hook print one line each' do
      CombatTrainer.register_plugin(UnfinishedPlugin.new)
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 1)
      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 2)

      line = 'Plugin UnfinishedPlugin raised NotImplementedError in warhorn_cooldown_active?: ' \
             'warhorn_cooldown_active? not done (room 1) (hook skipped; later errors from it print only under $debug_mode_ct)'
      expect(displayed_messages).to eq([line, line])
    end

    it 'skips a plugin that recurses without end (SystemStackError), uses the next answer and prints it once' do
      responder = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(RecursingPlugin.new)
      CombatTrainer.register_plugin(responder)

      results = Array.new(2) { CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 8) }

      expect(results).to eq([true, true])
      expect(responder.calls).to eq([[:warhorn_cooldown_active?, { room_id: 8 }]] * 2)
      expect(displayed_messages).to match(
        [a_string_matching(/\APlugin RecursingPlugin raised SystemStackError in warhorn_cooldown_active\?: .*\(hook skipped; /)]
      )
    end

    it 'keeps a StandardError from a plugin hook silent without $debug_mode_ct' do
      CombatTrainer.register_plugin(ExplodingPlugin.new)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 9)

      expect(displayed_messages).to be_empty
    end

    it 'lets SystemExit from a plugin through: only StandardError and ScriptError are isolated' do
      quitter = Class.new { def warhorn_cooldown_active?(room_id:) = raise(SystemExit, "exit in room #{room_id}") }.new
      later = RecordingPlugin.new(return_value: true)
      CombatTrainer.register_plugin(quitter)
      CombatTrainer.register_plugin(later)

      expect { CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 2) }.to raise_error(SystemExit, 'exit in room 2')
      expect(later.calls).to be_empty
    end

    it 'echoes the plugin error under $debug_mode_ct' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(ExplodingPlugin.new)

      CombatTrainer.fire_hook(:warhorn_cooldown_active?, room_id: 9)

      expect(displayed_messages).to include(a_string_matching(/ExplodingPlugin error in warhorn_cooldown_active\?/))
    end

    it 'forwards positional and keyword arguments to the hook' do
      plugin = Class.new do
        attr_reader :calls

        def choose(*args, **kwargs) = (@calls = [args, kwargs]) && :done
      end.new
      CombatTrainer.register_plugin(plugin)
      state = Object.new

      expect(CombatTrainer.fire_hook(:choose, :trainer, state, counter: 42)).to eq(:done)
      expect(plugin.calls).to eq([[:trainer, state], { counter: 42 }])
    end
  end

  describe '.notify_hook (notification dispatch)' do
    it 'always returns nil, even when a plugin returns a value' do
      CombatTrainer.register_plugin(RecordingPlugin.new(return_value: :ignored))

      expect(CombatTrainer.notify_hook(:warhorn_applied, room_id: 1, type: 'egg')).to be_nil
    end

    it 'invokes every plugin that implements the hook, not just the first' do
      first = RecordingPlugin.new
      second = RecordingPlugin.new
      CombatTrainer.register_plugin(first)
      CombatTrainer.register_plugin(second)

      CombatTrainer.notify_hook(:warhorn_applied, room_id: 3, type: 'warhorn')

      expect(first.calls).to eq([[:warhorn_applied, { room_id: 3, type: 'warhorn' }]])
      expect(second.calls).to eq([[:warhorn_applied, { room_id: 3, type: 'warhorn' }]])
    end

    it 'continues notifying the remaining plugins after one raises' do
      survivor = RecordingPlugin.new
      CombatTrainer.register_plugin(ExplodingPlugin.new)
      CombatTrainer.register_plugin(survivor)

      expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 4, type: 'egg') }.not_to raise_error
      expect(survivor.calls).to eq([[:warhorn_applied, { room_id: 4, type: 'egg' }]])
    end

    it 'skips plugins that do not implement the hook' do
      CombatTrainer.register_plugin(InertPlugin.new)

      expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 4, type: 'egg') }.not_to raise_error
    end

    it 'continues notifying the remaining plugins after one raises NotImplementedError (a ScriptError)' do
      survivor = RecordingPlugin.new
      CombatTrainer.register_plugin(UnfinishedPlugin.new)
      CombatTrainer.register_plugin(survivor)

      expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 4, type: 'egg') }.not_to raise_error
      expect(survivor.calls).to eq([[:warhorn_applied, { room_id: 4, type: 'egg' }]])
    end

    it 'echoes a NotImplementedError under $debug_mode_ct and still returns nil' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      expect(CombatTrainer.notify_hook(:warhorn_applied, room_id: 4, type: 'egg')).to be_nil
      expect(displayed_messages).to include('Plugin UnfinishedPlugin error in warhorn_applied: warhorn_applied not done (egg in 4)')
    end

    it 'continues notifying the remaining plugins after one raises LoadError, and prints it once without $debug_mode_ct' do
      survivor = RecordingPlugin.new
      CombatTrainer.register_plugin(MissingGemPlugin.new)
      CombatTrainer.register_plugin(survivor)

      2.times { expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 6, type: 'egg') }.not_to raise_error }
      expect(survivor.calls).to eq([[:warhorn_applied, { room_id: 6, type: 'egg' }]] * 2)
      expect(displayed_messages).to eq(
        ['Plugin MissingGemPlugin raised LoadError in warhorn_applied: cannot load such file -- redis (egg in 6) ' \
         '(hook skipped; later errors from it print only under $debug_mode_ct)']
      )
    end

    it 'continues notifying the remaining plugins after one recurses without end (SystemStackError)' do
      survivor = RecordingPlugin.new
      CombatTrainer.register_plugin(RecursingPlugin.new)
      CombatTrainer.register_plugin(survivor)

      expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 7, type: 'egg') }.not_to raise_error
      expect(survivor.calls).to eq([[:warhorn_applied, { room_id: 7, type: 'egg' }]])
    end

    it 'lets SystemExit from a plugin through and skips the rest: only StandardError and ScriptError are isolated' do
      quitter = Class.new { def warhorn_applied(room_id:, type:) = raise(SystemExit, "exit on #{type} in #{room_id}") }.new
      later = RecordingPlugin.new
      CombatTrainer.register_plugin(quitter)
      CombatTrainer.register_plugin(later)

      expect { CombatTrainer.notify_hook(:warhorn_applied, room_id: 4, type: 'egg') }.to raise_error(SystemExit, 'exit on egg in 4')
      expect(later.calls).to be_empty
    end
  end

  # combat_tick used to go through fire_hook, whose first non-nil answer hid a
  # later plugin's :break. break_requested? polls every plugin.
  describe '.break_requested? (break dispatch)' do
    it 'is false when no plugins are registered' do
      expect(CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)).to be(false)
    end

    it 'is false when registered plugins do not implement the hook' do
      CombatTrainer.register_plugin(InertPlugin.new)

      expect(CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)).to be(false)
    end

    [:continue, false, true].each do |earlier_answer|
      it "is true when a later plugin returns :break after an earlier one returned #{earlier_answer.inspect}" do
        earlier = RecordingPlugin.new(return_value: earlier_answer)
        breaker = RecordingPlugin.new(return_value: :break)
        CombatTrainer.register_plugin(earlier)
        CombatTrainer.register_plugin(breaker)

        expect(CombatTrainer.break_requested?(:combat_tick, :trainer, :state, counter: 7)).to be(true)
        expect(breaker.calls).to eq([[:combat_tick, %i[trainer state], { counter: 7 }]])
      end
    end

    it 'still invokes the plugins after one that returns :break' do
      breaker = RecordingPlugin.new(return_value: :break)
      later = RecordingPlugin.new(return_value: nil)
      CombatTrainer.register_plugin(breaker)
      CombatTrainer.register_plugin(later)

      expect(CombatTrainer.break_requested?(:combat_tick, :trainer, :state, counter: 2)).to be(true)
      expect(later.calls).to eq([[:combat_tick, %i[trainer state], { counter: 2 }]])
    end

    it 'is false when no plugin returns exactly :break (the string, :stop and true do not count)' do
      ['break', :stop, true, nil].each { |answer| CombatTrainer.register_plugin(RecordingPlugin.new(return_value: answer)) }

      expect(CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)).to be(false)
    end

    it 'skips a plugin that raises (StandardError or NotImplementedError) and still sees a later :break' do
      breaker = RecordingPlugin.new(return_value: :break)
      [ExplodingPlugin.new, UnfinishedPlugin.new, breaker].each { |plugin| CombatTrainer.register_plugin(plugin) }

      result = nil
      expect { result = CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 3) }.not_to raise_error
      expect(result).to be(true)
      expect(breaker.calls.size).to eq(1)
    end

    it 'prints the first ScriptError from a plugin without $debug_mode_ct, as fire_hook does' do
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)
      CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 2)

      expect(displayed_messages).to eq(
        [
          'Plugin UnfinishedPlugin raised NotImplementedError in combat_tick: combat_tick not done (tick 1) ' \
          '(hook skipped; later errors from it print only under $debug_mode_ct)'
        ]
      )
    end

    it 'echoes every plugin error under $debug_mode_ct, as fire_hook does' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(UnfinishedPlugin.new)

      CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)
      CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 2)

      expect(displayed_messages).to eq(
        [
          'Plugin UnfinishedPlugin error in combat_tick: combat_tick not done (tick 1)',
          'Plugin UnfinishedPlugin error in combat_tick: combat_tick not done (tick 2)'
        ]
      )
    end

    # respond_to? gating: without it the plugin's NoMethodError would be
    # swallowed as a StandardError, and under $debug_mode_ct every plugin
    # lacking a hook would print an error line on every tick and notify.
    it 'never calls a plugin that lacks the hook, so nothing prints even under $debug_mode_ct' do
      $debug_mode_ct = true
      CombatTrainer.register_plugin(InertPlugin.new)

      CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 1)
      CombatTrainer.notify_hook(:warhorn_applied, room_id: 1, type: 'egg')

      expect(displayed_messages).to be_empty
    end

    it 'lets SystemExit from a plugin through and skips the rest' do
      quitter = Class.new { def combat_tick(_trainer, _game_state, counter:) = raise(SystemExit, "exit on tick #{counter}") }.new
      later = RecordingPlugin.new(return_value: :break)
      CombatTrainer.register_plugin(quitter)
      CombatTrainer.register_plugin(later)

      expect { CombatTrainer.break_requested?(:combat_tick, nil, nil, counter: 5) }.to raise_error(SystemExit, 'exit on tick 5')
      expect(later.calls).to be_empty
    end
  end

  describe 'method_missing forwarding' do
    it 'forwards an unknown call to the first plugin that responds' do
      trainer = CombatTrainer.allocate
      plugin = RecordingPlugin.new
      CombatTrainer.register_plugin(plugin)

      expect(trainer.custom_command('x')).to eq('handled:x')
      expect(plugin.calls).to eq([[:custom_command, ['x']]])
    end

    it 'reports respond_to? true when a plugin implements the method' do
      trainer = CombatTrainer.allocate
      CombatTrainer.register_plugin(RecordingPlugin.new)

      expect(trainer.respond_to?(:custom_command)).to be(true)
    end

    it 'raises NoMethodError when no registered plugin can handle the call' do
      trainer = CombatTrainer.allocate
      CombatTrainer.register_plugin(InertPlugin.new)

      expect { trainer.totally_unknown_method }.to raise_error(NoMethodError)
    end
  end
end

# ===========================================================================
# CombatTrainer after a SafetyProcess stop
#
# A safety escape stop (Vanish, stunned at low health, bleeding) used to only
# set @stop: the rest of that tick still ran every process, and the clean-up
# then went into its 'kill' step, attacking for up to 120 s. Real case:
# Rhodium 2026-11-17 02:07:24-28 UTC, Khri Vanish at health 87 < 90, then
# 'maneuver doublestrike', 'slap' and 'engage' before hunting-buddy stopped
# combat-trainer, then 'retreat' (the stow step) and 'release spell' (the
# before_dying block) while the thief was meant to be unseen.
#
# The combat-loop examples drive the real CombatTrainer#start_combat, the real
# SafetyProcess and the real GameState clean-up steps. The combat processes
# are two stand-ins, in the real process order:
# - the cleaner, first, in SpellProcess, PetProcess and SetupProcess's place:
#   at 'clear_magic', 'dismiss_pet' and 'stow' it finishes the step and ends
#   the tick, as each of them does (they return true there), so nothing
#   behind it runs once the kill is over;
# - the attacker, last, in AttackProcess's place: each run of the real one
#   can send an attack, so it records every run. While nothing has stopped,
#   its second run's reply changes the character's state (second_attack_reply);
#   in the 'kill' step its second run ends the step, as LootProcess does once
#   the last creature has died.
# ===========================================================================
RSpec.describe 'CombatTrainer after a SafetyProcess stop' do
  before(:each) do
    ct_setup
    CombatTrainer.registered_plugins.clear
    allow(Script).to receive(:running?).and_return(false)
    DRStats.health = 100
    DRStats.concentration = 100
  end

  # A real SafetyProcess at base.yaml's safety settings (stop_hunting_if_bleeding
  # true, every other stop off) with the given ones changed. Its housekeeping
  # after the stop decision (item recovery, lodged and parasite tending, dodges)
  # is stubbed: none of it decides a stop. Its danger retreats (in_danger?,
  # keep_away) are stubbed too unless `real_retreats`.
  def safety_process(real_retreats: false, **settings)
    process = SafetyProcess.allocate
    { equipment_manager: double('EquipmentManager'), health_threshold: 0, stop_on_bleeding: true,
      safety_exit_on_bleeding: false, safety_exit_when_stunned: false,
      safety_concentration_minimum: 0, safety_escape_health_threshold: nil }
      .merge(settings).each { |name, value| process.instance_variable_set(:"@#{name}", value) }
    %i[check_item_recovery tend_lodged tend_parasite active_mitigation].each { |name| allow(process).to receive(name) }
    unless real_retreats
      allow(process).to receive(:keep_away)
      allow(process).to receive(:in_danger?).and_return(false)
    end
    process
  end

  # A real GameState holding only what its clean-up steps read, at base.yaml's
  # skip_last_kill: false.
  def game_state(stop_on_bleeding: true)
    state = GameState.allocate
    state.instance_variable_set(:@stop_on_bleeding, stop_on_bleeding)
    state.instance_variable_set(:@skip_last_kill, false)
    state.instance_variable_set(:@clean_up_step, nil)
    state.instance_variable_set(:@retreating, false)
    state
  end

  # Runs the real CombatTrainer#start_combat until its clean-up is done and
  # returns, in order, [:step, <clean-up step>] for each tick's first process
  # run (the cleaner's), [:attack, <clean-up step>] for each attacker run,
  # [:reply] when the second attack's reply comes in and [:echo, <text>] for
  # each SafetyProcess message.
  def run_combat(safety, state, second_attack_reply:)
    events = []
    cleaner = Object.new
    cleaner.define_singleton_method(:execute) do |game_state|
      events << [:step, game_state.clean_up_step]
      next false unless %w[clear_magic dismiss_pet stow].include?(game_state.clean_up_step)

      game_state.next_clean_up_step
      true
    end
    attacker = Object.new
    runs_in_step = Hash.new(0)
    attacker.define_singleton_method(:execute) do |game_state|
      events << [:attack, game_state.clean_up_step]
      runs_in_step[game_state.clean_up_step] += 1
      if game_state.clean_up_step.nil? && runs_in_step[nil] == 2
        events << [:reply]
        second_attack_reply.call
      end
      game_state.next_clean_up_step if game_state.finish_killing? && runs_in_step['kill'] == 2
      false
    end
    trainer = CombatTrainer.allocate
    { stop: false, equipment_manager: double('EquipmentManager', empty_hands: nil), safety_process: safety,
      combat_processes: [cleaner, attacker], game_state: state, loop_tick: 0 }
      .each { |name, value| trainer.instance_variable_set(:"@#{name}", value) }
    ticks = 0
    allow(trainer).to receive(:pause) { raise 'the combat loop never finished its clean-up' if (ticks += 1) > 50 }
    allow(trainer).to receive(:waitrt?)
    allow(safety).to receive(:echo) { |text| events << [:echo, text] }
    $COMBAT_TRAINER = trainer
    trainer.start_combat
    events
  end

  def after_reply(events) = events.drop_while { |kind, _| kind != :reply }.drop(1)
  def attacks_after_reply(events) = after_reply(events).select { |kind, _| kind == :attack }.map(&:last)
  def steps_after_reply(events) = after_reply(events).select { |kind, _| kind == :step }.map(&:last)

  describe 'an escape stop' do
    it 'sends no attack after a Thief Vanish at health 87 < 90, and cleans up without the kill' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      safety = safety_process(safety_escape_health_threshold: 90)

      events = run_combat(safety, game_state, second_attack_reply: -> { DRStats.health = 87 })

      expect(after_reply(events)).to include([:echo, 'Health below 90. Activating Vanish and stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
      expect($HUNTING_BUDDY).to have_received(:stop_hunting)
    end

    it 'sends no attack after a failed Vanish either (activate_khri? false), and cleans up without the kill' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(false)
      safety = safety_process(safety_escape_health_threshold: 90)

      events = run_combat(safety, game_state, second_attack_reply: -> { DRStats.health = 87 })

      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'sends no attack after a stun at health 89 < 90 with safety_exit_when_stunned, and cleans up without the kill' do
      DRStats.guild = 'Warrior Mage'
      safety = safety_process(safety_exit_when_stunned: true, safety_escape_health_threshold: 90)

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        DRStats.health = 89
        $stunned = true
      })

      expect(after_reply(events)).to include([:echo, 'Stunned with low health. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'Vanishes, not the stun exit, when a Thief is stunned at health 70 < 90 with safety_exit_when_stunned: Vanish outranks the plain stops' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      safety = safety_process(safety_exit_when_stunned: true, safety_escape_health_threshold: 90)
      allow(safety).to receive(:pause) { $stunned = false } # the stun wears off before Vanish

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        DRStats.health = 70
        $stunned = true
      })

      expect(DRCA).to have_received(:activate_khri?).once
      expect(after_reply(events)).not_to include([:echo, 'Stunned with low health. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'sends no attack on the tick of a bleed stop (stop_hunting_if_bleeding, no heal-over-time), which already skipped the kill' do
      safety = safety_process(stop_on_bleeding: true)

      events = run_combat(safety, game_state(stop_on_bleeding: true), second_attack_reply: -> { $bleeding = true })

      expect(after_reply(events)).to include([:echo, 'Bleeding. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'sends no attack after a bleed stop from the deprecated safety_exit_on_bleeding with stop_hunting_if_bleeding off, and cleans up without the kill' do
      safety = safety_process(stop_on_bleeding: false, safety_exit_on_bleeding: true)

      events = run_combat(safety, game_state(stop_on_bleeding: false), second_attack_reply: -> { $bleeding = true })

      expect(after_reply(events)).to include([:echo, 'Bleeding. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end
  end

  describe 'a halt' do
    it 'keeps the last kill after a concentration stop (10 < safety_concentration_minimum 50): attacks that tick and through the kill step' do
      safety = safety_process(safety_concentration_minimum: 50)

      events = run_combat(safety, game_state, second_attack_reply: -> { DRStats.concentration = 10 })

      expect(after_reply(events)).to include([:echo, 'Concentration below 50. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([nil, 'kill', 'kill'])
      expect(steps_after_reply(events)).to eq([nil, 'kill', 'kill', 'clear_magic', 'dismiss_pet', 'stow'])
    end
  end

  describe 'CombatTrainer#stop' do
    it 'keeps the last kill on a bare stop, as hunting-buddy, ulfhara and fleet managers send it' do
      events = run_combat(safety_process, game_state, second_attack_reply: -> { $COMBAT_TRAINER.stop })

      expect(attacks_after_reply(events)).to eq(%w[kill kill])
      expect(steps_after_reply(events)).to eq(%w[kill kill clear_magic dismiss_pet stow])
    end

    it 'skips the kill on stop(emergency: true) sent partway through a tick, from the end of that tick' do
      events = run_combat(safety_process, game_state, second_attack_reply: -> { $COMBAT_TRAINER.stop(emergency: true) })

      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'still skips the kill when a bare stop follows stop(emergency: true), as hunting-buddy sends one after a safety stop' do
      events = run_combat(safety_process, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop(emergency: true)
        $COMBAT_TRAINER.stop
      })

      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'skips the kill when stop(emergency: true) follows a bare stop before the clean-up starts' do
      events = run_combat(safety_process, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        $COMBAT_TRAINER.stop(emergency: true)
      })

      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end
  end

  describe 'CombatTrainer#hidden_after_vanish?' do
    it 'is false before the GameState is built (the before_dying block can run that early)' do
      expect(CombatTrainer.allocate.hidden_after_vanish?).to be(false)
    end
  end

  # After Vanish the clean-up leaves out its own retreat while the thief is
  # still unseen: combat-trainer can run alone or under
  # ulfhara/arenawatch, where nothing else retreats for it, and whether a
  # retreat ends Vanish's hiding is untested in game.
  describe "SetupProcess's stow step after a safety Vanish" do
    # Runs one real SafetyProcess tick in which a Thief at health 87 < 90 uses
    # Khri Vanish, which goes through when `vanish_works`, and returns the
    # GameState it ran on.
    def game_state_after_vanish(vanish_works:)
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      DRStats.health = 87
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(vanish_works)
      state = game_state
      safety_process(safety_escape_health_threshold: 90).execute(state)
      state
    end

    # Runs the real SetupProcess#execute in the 'stow' step with a scimitar in
    # hand; returns the EquipmentManager double it stowed through.
    def run_stow_step(state)
      state.instance_variable_set(:@clean_up_step, 'stow')
      allow(state).to receive_messages(summoned_info: nil, weapon_name: 'scimitar')
      allow(state).to receive(:sheath_whirlwind_offhand)
      equipment = double('EquipmentManager', stow_weapon: nil)
      setup = SetupProcess.allocate
      setup.instance_variable_set(:@equipment_manager, equipment)
      allow(setup).to receive(:waitrt?)
      allow(DRC).to receive(:retreat)
      setup.execute(state)
      equipment
    end

    it 'stows the weapon without retreating while still invisible after a Vanish that went through' do
      state = game_state_after_vanish(vanish_works: true)
      $invisible = true

      equipment = run_stow_step(state)

      expect(DRC).not_to have_received(:retreat)
      expect(equipment).to have_received(:stow_weapon).with('scimitar')
      expect(state.clean_up_step).to eq('done')
    end

    it 'does not retreat while hidden (not invisible) after a Vanish that went through' do
      state = game_state_after_vanish(vanish_works: true)
      $hidden = true

      run_stow_step(state)

      expect(DRC).not_to have_received(:retreat)
    end

    it 'retreats once neither hidden nor invisible any more after a Vanish that went through' do
      state = game_state_after_vanish(vanish_works: true)
      $invisible = false
      $hidden = false

      run_stow_step(state)

      expect(DRC).to have_received(:retreat)
    end

    it 'retreats after a Vanish that failed (activate_khri? false), even while hidden' do
      state = game_state_after_vanish(vanish_works: false)
      $hidden = true

      run_stow_step(state)

      expect(DRC).to have_received(:retreat)
    end

    it 'retreats while hidden when no safety Vanish happened (a hidden hunter at the normal end of a hunt)' do
      state = game_state
      $hidden = true

      run_stow_step(state)

      expect(DRC).to have_received(:retreat)
    end
  end

  # Before the 'stow' step the clean-up (clear_magic, dismiss_pet) has no use
  # for a new weapon, stance or armor; in game a Vanish escape still sent
  # 'get my light pernach' and 'stance set' right after the Vanish (Barrask,
  # 2026-12-13 20:16:55). The 'kill' step keeps fighting, so it still does.
  describe "SetupProcess's weapon, stance and armor steps during the clean-up" do
    # A SetupProcess whose gear steps are spies; returns [setup, calls].
    def setup_with_gear_spies
      calls = []
      setup = SetupProcess.allocate
      setup.instance_variable_set(:@equipment_manager, double('EquipmentManager'))
      setup.instance_variable_set(:@cycle_regalia, false)
      allow(setup).to receive(:waitrt?)
      %i[determine_next_to_train check_weapon check_stance check_armor_swap].each do |step|
        allow(setup).to receive(step) do
          calls << step
          false # what check_weapon answers when it dropped no skill
        end
      end
      [setup, calls]
    end

    def state_in_clean_up_step(step)
      state = game_state
      state.instance_variable_set(:@clean_up_step, step)
      allow(state).to receive(:update_room_npcs)
      allow(state).to receive_messages(dancing?: false, retreating?: false, parrying: false)
      state
    end

    %w[clear_magic dismiss_pet].each do |step|
      it "wields nothing and changes no stance or armor in the #{step} step" do
        setup, calls = setup_with_gear_spies

        result = setup.execute(state_in_clean_up_step(step))

        expect(calls).to be_empty
        expect(result).to be(false)
      end
    end

    it 'wields nothing in the first clean-up tick after a safety Vanish (the emergency stop skips the kill step)' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      DRStats.health = 87
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      state = game_state
      allow(state).to receive(:update_room_npcs)
      allow(state).to receive_messages(dancing?: false, retreating?: false, parrying: false)
      safety_process(safety_escape_health_threshold: 90).execute(state)
      state.next_clean_up_step(skip_kill: true)
      setup, calls = setup_with_gear_spies

      setup.execute(state)

      expect(state.clean_up_step).to eq('clear_magic')
      expect(calls).to be_empty
    end

    it "still picks and wields the weapon in the 'kill' step, which keeps fighting" do
      setup, calls = setup_with_gear_spies

      setup.execute(state_in_clean_up_step('kill'))

      expect(calls).to eq(%i[determine_next_to_train check_weapon check_stance check_armor_swap])
    end

    it 'picks and wields the weapon on a hunting tick (no clean-up)' do
      setup, calls = setup_with_gear_spies

      setup.execute(state_in_clean_up_step(nil))

      expect(calls).to eq(%i[determine_next_to_train check_weapon check_stance check_armor_swap])
    end
  end

  # The same rule for SafetyProcess's own danger retreats: in_danger? (health
  # below 75) and keep_away (a creature closed to melee or pole range, while
  # retreating) send no retreat while the thief is still unseen after Vanish.
  describe "SafetyProcess's danger retreats after a safety Vanish" do
    before(:each) do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRC).to receive(:retreat)
    end

    # A real SafetyProcess, danger retreats included, for a Thief at
    # safety_escape_health_threshold 90 whose Khri Vanish goes through when
    # `vanish_works` and then shows the character invisible.
    def vanishing_safety(vanish_works:)
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish') do
        $invisible = vanish_works
        vanish_works
      end
      safety_process(real_retreats: true, safety_escape_health_threshold: 90)
    end

    it 'sends no retreat on the tick of a Vanish at health 60 (< 75) that went through' do
      DRStats.health = 60
      state = game_state

      vanishing_safety(vanish_works: true).execute(state)

      expect(state.hidden_after_vanish?).to be(true)
      expect(DRC).not_to have_received(:retreat)
    end

    it 'sends no retreat during the clean-up when a creature closes to melee range while still invisible after Vanish' do
      DRStats.health = 60
      state = game_state
      safety = vanishing_safety(vanish_works: true)
      safety.execute(state)
      state.instance_variable_set(:@clean_up_step, 'clear_magic') # the emergency stop's clean-up
      DRStats.health = 100
      state.instance_variable_set(:@retreating, true)
      Flags['ct-engaged'] = true

      safety.execute(state)

      expect(DRC).not_to have_received(:retreat)
    end

    it 'retreats once seen again after a Vanish that went through, health still 60' do
      DRStats.health = 60
      state = game_state
      safety = vanishing_safety(vanish_works: true)
      safety.execute(state)
      state.instance_variable_set(:@clean_up_step, 'clear_magic') # the emergency stop's clean-up
      $invisible = false

      safety.execute(state)

      expect(DRC).to have_received(:retreat).once
    end

    it 'retreats at health 60 on the tick of a Vanish that failed' do
      DRStats.health = 60

      vanishing_safety(vanish_works: false).execute(game_state)

      expect(DRC).to have_received(:retreat)
    end

    it 'still recovers items, tends lodged items and parasites and dodges while still invisible after Vanish' do
      DRStats.health = 60
      state = game_state
      safety = vanishing_safety(vanish_works: true)
      safety.execute(state)
      state.instance_variable_set(:@clean_up_step, 'clear_magic') # the emergency stop's clean-up

      safety.execute(state)

      expect(state.hidden_after_vanish?).to be(true)
      expect(safety).to have_received(:check_item_recovery).with(state).twice
      %i[tend_lodged tend_parasite active_mitigation].each { |name| expect(safety).to have_received(name).twice }
    end
  end

  # A Vanish, stun or bleed escape that comes up during the last kill (the
  # 'kill' step a bare stop or the concentration halt starts) ends the kill:
  # the escape goes out and the clean-up moves straight on to 'clear_magic'.
  describe 'an escape during the last kill' do
    it 'Vanishes and ends the kill when a Thief falls to health 87 < 90 as a bare stop comes in' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      safety = safety_process(safety_escape_health_threshold: 90)

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.health = 87
      })

      expect(after_reply(events)).to include([:echo, 'Health below 90. Activating Vanish and stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
      expect(DRCA).to have_received(:activate_khri?).once
    end

    it 'ends the kill when stunned at health 70 < 80 with safety_exit_when_stunned during it' do
      safety = safety_process(safety_exit_when_stunned: true)

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.health = 70
        $stunned = true
      })

      expect(after_reply(events)).to include([:echo, 'Stunned with low health. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'Vanishes, not the stun exit, when a Thief is stunned at health 70 < 90 with safety_exit_when_stunned during it: Vanish outranks the plain stops' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      safety = safety_process(safety_exit_when_stunned: true, safety_escape_health_threshold: 90)
      allow(safety).to receive(:pause) { $stunned = false } # the stun wears off before Vanish

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.health = 70
        $stunned = true
      })

      expect(DRCA).to have_received(:activate_khri?).once
      expect(after_reply(events)).to include([:echo, 'Stunned. Waiting for it to clear, then activating Vanish and stopping hunt.'])
      expect(after_reply(events)).not_to include([:echo, 'Stunned with low health. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'ends the kill when bleeding starts during it under the deprecated safety_exit_on_bleeding' do
      safety = safety_process(stop_on_bleeding: false, safety_exit_on_bleeding: true)

      events = run_combat(safety, game_state(stop_on_bleeding: false), second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        $bleeding = true
      })

      expect(after_reply(events)).to include([:echo, 'Bleeding. Stopping hunt.'])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
    end

    it 'keeps the kill when concentration falls below the minimum during it: a halt, not an escape' do
      safety = safety_process(safety_concentration_minimum: 50)

      events = run_combat(safety, game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.concentration = 10
      })

      expect(after_reply(events).map(&:first)).not_to include(:echo)
      expect(attacks_after_reply(events)).to eq(%w[kill kill])
    end
  end

  # SafetyProcess used to call a bare stop_hunting, so
  # hunting-buddy reported every combat-trainer safety stop as :manual_stop
  # ("manual intervention"; Rhodium 2026-11-17 15:07:28 after a Vanish), and
  # combat-trainer kept no stop reason another script could read. Each safety
  # stop now names its cause to hunting-buddy and in
  # CombatTrainer#last_stop_reason.
  describe 'the stop reason' do
    it 'names a Thief Vanish at health 87 < 90 :ct_vanish' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)

      run_combat(safety_process(safety_escape_health_threshold: 90), game_state, second_attack_reply: -> { DRStats.health = 87 })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_vanish).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_vanish)
    end

    it 'names a stun at health 89 < 90 with safety_exit_when_stunned :ct_stunned' do
      DRStats.guild = 'Warrior Mage'

      run_combat(safety_process(safety_exit_when_stunned: true, safety_escape_health_threshold: 90), game_state,
                 second_attack_reply: lambda {
                   DRStats.health = 89
                   $stunned = true
                 })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_stunned).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_stunned)
    end

    it 'names concentration 10 < safety_concentration_minimum 50 :ct_concentration' do
      run_combat(safety_process(safety_concentration_minimum: 50), game_state, second_attack_reply: -> { DRStats.concentration = 10 })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_concentration).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_concentration)
    end

    it 'names a bleed with no heal-over-time (stop_hunting_if_bleeding) :bleeding' do
      run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: -> { $bleeding = true })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:bleeding).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end

    it 'names a bleed at health 79 < 80 despite an active Heal :bleeding' do
      DRSpells._set_active_spells({ 'Heal' => 20 })

      run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: lambda {
        DRStats.health = 79
        $bleeding = true
      })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:bleeding).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end

    it 'names a bleed under the deprecated safety_exit_on_bleeding :bleeding' do
      run_combat(safety_process(stop_on_bleeding: false, safety_exit_on_bleeding: true), game_state(stop_on_bleeding: false),
                 second_attack_reply: -> { $bleeding = true })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:bleeding).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end

    it 'names a stun that comes up during the last kill a bare stop started :ct_stunned: the bare stop names no reason' do
      run_combat(safety_process(safety_exit_when_stunned: true), game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.health = 70
        $stunned = true
      })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_stunned).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_stunned)
    end

    # Under stop_hunting_if_bleeding a bleed skips the last kill, so only the
    # deprecated safety_exit_on_bleeding reaches the escape during it.
    it 'names a bleed that starts during the last kill a bare stop started (safety_exit_on_bleeding) :bleeding' do
      run_combat(safety_process(stop_on_bleeding: false, safety_exit_on_bleeding: true), game_state(stop_on_bleeding: false),
                 second_attack_reply: lambda {
                   $COMBAT_TRAINER.stop
                   $bleeding = true
                 })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:bleeding).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end

    it 'names a Thief Vanish during the last kill a bare stop started :ct_vanish' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)

      run_combat(safety_process(safety_escape_health_threshold: 90), game_state, second_attack_reply: lambda {
        $COMBAT_TRAINER.stop
        DRStats.health = 87
      })

      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_vanish).once
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_vanish)
    end

    it 'keeps the first reason when a Vanish follows the concentration halt during its last kill, as hunting-buddy keeps its first cause' do
      DRStats.guild = 'Thief'
      DRSpells._set_known_spells({ 'Vanish' => true })
      allow(DRCA).to receive(:activate_khri?).with(false, 'Vanish').and_return(true)
      safety = safety_process(safety_concentration_minimum: 50, safety_escape_health_threshold: 90)
      # The Thief's health drops at the end of the halt's tick (its housekeeping
      # runs after the bail-out chain), so the Vanish comes up in the kill step.
      allow(safety).to receive(:active_mitigation) { DRStats.health = 87 if DRStats.concentration == 10 }

      events = run_combat(safety, game_state, second_attack_reply: -> { DRStats.concentration = 10 })

      expect(after_reply(events)).to include([:echo, 'Concentration below 50. Stopping hunt.'],
                                             [:echo, 'Health below 90. Activating Vanish and stopping hunt.'])
      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_concentration).ordered
      expect($HUNTING_BUDDY).to have_received(:stop_hunting).with(:ct_vanish).ordered
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_concentration)
    end

    it 'is nil before any stop and after a bare stop, as hunting-buddy, ulfhara and fleet managers send it' do
      trainer = CombatTrainer.allocate
      expect(trainer.last_stop_reason).to be_nil

      run_combat(safety_process, game_state, second_attack_reply: -> { $COMBAT_TRAINER.stop })

      expect($COMBAT_TRAINER.last_stop_reason).to be_nil
    end

    # Version skew: a partial ;repository update or a
    # custom/ copy can leave a hunting-buddy whose stop_hunting takes no
    # argument. Passing it a cause would raise ArgumentError inside stop_hunt,
    # before combat-trainer itself was told to stop.
    it 'stops an older hunting-buddy whose stop_hunting takes no argument with a bare call, and still stops combat-trainer' do
      older_buddy = Class.new do
        attr_reader :stop_hunting_calls

        def stop_hunting
          (@stop_hunting_calls ||= []) << :called
        end
      end.new
      $HUNTING_BUDDY = older_buddy

      events = run_combat(safety_process(safety_exit_when_stunned: true), game_state, second_attack_reply: lambda {
        DRStats.health = 70
        $stunned = true
      })

      expect(older_buddy.stop_hunting_calls).to eq([:called])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:ct_stunned)
    end

    it 'passes the cause to a stop_hunting that takes it as a splat' do
      splat_buddy = Class.new do
        attr_reader :causes

        def stop_hunting(*causes)
          (@causes ||= []).concat(causes)
        end
      end.new
      $HUNTING_BUDDY = splat_buddy

      run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: -> { $bleeding = true })

      expect(splat_buddy.causes).to eq([:bleeding])
    end

    it 'passes the cause to a stop_hunting that requires it, rather than calling it bare' do
      required_buddy = Class.new do
        attr_reader :causes

        def stop_hunting(cause)
          (@causes ||= []) << cause
        end
      end.new
      $HUNTING_BUDDY = required_buddy

      events = run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: -> { $bleeding = true })

      expect(required_buddy.causes).to eq([:bleeding])
      expect(after_reply(events).map(&:last)).not_to include(a_string_matching(/stop_hunting raised/))
    end

    it 'calls a stop_hunting that takes only keywords bare, not with a positional cause it would reject' do
      keyword_buddy = Class.new do
        attr_reader :calls

        def stop_hunting(note: nil)
          (@calls ||= []) << note
        end
      end.new
      $HUNTING_BUDDY = keyword_buddy

      run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: -> { $bleeding = true })

      expect(keyword_buddy.calls).to eq([nil])
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end

    it 'still stops combat-trainer, and says why, when hunting-buddy raises from stop_hunting' do
      broken_buddy = double('HuntingBuddy')
      allow(broken_buddy).to receive(:stop_hunting).and_raise(NoMethodError, "undefined method 'strip'")
      $HUNTING_BUDDY = broken_buddy

      events = run_combat(safety_process(stop_on_bleeding: true), game_state, second_attack_reply: -> { $bleeding = true })

      expect(after_reply(events)).to include([:echo, "hunting-buddy's stop_hunting raised NoMethodError: undefined method 'strip'; stopping combat-trainer anyway"])
      expect(attacks_after_reply(events)).to eq([])
      expect(steps_after_reply(events)).to eq(%w[clear_magic dismiss_pet stow])
      expect($COMBAT_TRAINER.last_stop_reason).to eq(:bleeding)
    end
  end
end

# ===========================================================================
# CombatTrainer#running however the combat loop ends
#
# hunting-buddy's final wait (hunting-buddy.lic hunt) is
#   pause 1 while $COMBAT_TRAINER.running || Script.running?('combat-trainer')
# #running used to turn false only when the clean-up finished. A combat_tick
# plugin's :break, an exception out of the loop or a ;kill left it true after
# the script had ended, and hunting-buddy waited forever.
#
# The examples drive the real CombatTrainer#start_combat over a real GameState
# that holds only its clean-up step. The one combat process is a stand-in that
# can finish the clean-up's last step ('stow') as SetupProcess does, or raise.
# ===========================================================================
RSpec.describe 'CombatTrainer#running however the combat loop ends' do
  before(:each) do
    CombatTrainer.registered_plugins.clear
    allow(Script).to receive(:running?).and_return(false)
  end

  after(:each) do
    CombatTrainer.registered_plugins.clear
  end

  # A real GameState at the given clean-up step (nil: still hunting).
  def game_state_at(clean_up_step)
    state = GameState.allocate
    state.instance_variable_set(:@clean_up_step, clean_up_step)
    state
  end

  # A combat process stand-in that finishes the 'stow' step, as SetupProcess
  # does, and otherwise does nothing.
  def finishes_stow
    process = Object.new
    process.define_singleton_method(:execute) do |game_state|
      game_state.next_clean_up_step if game_state.clean_up_step == 'stow'
      false
    end
    process
  end

  # A CombatTrainer as #setup leaves it (running true, no stop), with the given
  # SafetyProcess and combat processes. Its pause is bounded: a loop that never
  # ends fails the example instead of hanging it.
  def trainer_with(game_state:, processes:, safety: double('SafetyProcess', execute: nil))
    trainer = CombatTrainer.allocate
    { equipment_manager: double('EquipmentManager', empty_hands: nil), safety_process: safety,
      combat_processes: processes, game_state: game_state, loop_tick: 0, stop: false, running: true }
      .each { |name, value| trainer.instance_variable_set(:"@#{name}", value) }
    ticks = 0
    allow(trainer).to receive(:pause) { raise 'the combat loop never ended' if (ticks += 1) > 50 }
    allow(trainer).to receive(:waitrt?)
    trainer
  end

  # A plugin that records what #running said when after_combat fired.
  def after_combat_recorder
    seen = []
    plugin = Object.new
    plugin.define_singleton_method(:after_combat) { |trainer, _game_state| seen << trainer.running }
    CombatTrainer.register_plugin(plugin)
    seen
  end

  it 'is false once the clean-up is done, and already false when after_combat fires' do
    trainer = trainer_with(game_state: game_state_at('stow'), processes: [finishes_stow])
    running_at_after_combat = after_combat_recorder

    trainer.start_combat

    expect(trainer.running).to be(false)
    expect(running_at_after_combat).to eq([false])
  end

  it "is false after a combat_tick plugin's :break while still hunting, and already false when after_combat fires" do
    breaker = Object.new
    breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 3 }
    CombatTrainer.register_plugin(breaker)
    running_at_after_combat = after_combat_recorder
    trainer = trainer_with(game_state: game_state_at(nil), processes: [finishes_stow])

    trainer.start_combat

    expect(trainer.running).to be(false)
    expect(running_at_after_combat).to eq([false])
  end

  it 'keeps hunting when a combat_tick plugin raises NotImplementedError every tick, until a later plugin breaks' do
    CombatTrainer.register_plugin(UnfinishedPlugin.new)
    breaker = Object.new
    breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 3 }
    CombatTrainer.register_plugin(breaker)
    running_at_after_combat = after_combat_recorder
    combat_runs = 0
    counting = Object.new
    counting.define_singleton_method(:execute) { |_game_state| (combat_runs += 1) && false }
    trainer = trainer_with(game_state: game_state_at(nil), processes: [counting])

    expect { trainer.start_combat }.not_to raise_error

    expect(combat_runs).to eq(3)
    expect(trainer.running).to be(false)
    expect(running_at_after_combat).to eq([false])
  end

  # The hook catalog promises that any plugin returning :break stops combat; the
  # first non-nil answer used to hide a later plugin's :break.
  [:continue, false].each do |earlier_answer|
    it "stops after the tick a later combat_tick plugin breaks on, though an earlier one returns #{earlier_answer.inspect} every tick" do
      earlier = Object.new
      earlier.define_singleton_method(:combat_tick) { |_trainer, _game_state, **_kwargs| earlier_answer }
      breaker = Object.new
      breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 3 }
      [earlier, breaker].each { |plugin| CombatTrainer.register_plugin(plugin) }
      running_at_after_combat = after_combat_recorder
      combat_runs = 0
      counting = Object.new
      counting.define_singleton_method(:execute) { |_game_state| (combat_runs += 1) && false }
      trainer = trainer_with(game_state: game_state_at(nil), processes: [counting])

      trainer.start_combat

      expect(combat_runs).to eq(3)
      expect(trainer.running).to be(false)
      expect(running_at_after_combat).to eq([false])
    end
  end

  it 'shows every combat_tick plugin every tick, including the tick an earlier plugin breaks on' do
    breaker = Object.new
    breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 2 }
    seen = []
    watcher = Object.new
    watcher.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| (seen << counter) && nil }
    [breaker, watcher].each { |plugin| CombatTrainer.register_plugin(plugin) }
    trainer = trainer_with(game_state: game_state_at(nil), processes: [])

    trainer.start_combat

    expect(seen).to eq([1, 2])
    expect(trainer.running).to be(false)
  end

  it 'finishes the clean-up and fires after_combat when a combat_tick plugin raises NotImplementedError' do
    CombatTrainer.register_plugin(UnfinishedPlugin.new)
    running_at_after_combat = after_combat_recorder
    trainer = trainer_with(game_state: game_state_at('stow'), processes: [finishes_stow])

    expect { trainer.start_combat }.not_to raise_error

    expect(trainer.instance_variable_get(:@game_state).done_cleaning_up?).to be(true)
    expect(running_at_after_combat).to eq([false])
  end

  [
    ['a combat process', ->(boom) { { processes: [boom] } }],
    ['SafetyProcess', ->(boom) { { processes: [], safety: boom } }]
  ].each do |raiser, roles|
    it "is false after #{raiser} raises partway through the hunt, and the error still ends start_combat" do
      boom = double('raises on its third run')
      runs = 0
      allow(boom).to receive(:execute) { raise NoMethodError, 'crash in the loop' if (runs += 1) == 3 }
      trainer = trainer_with(game_state: game_state_at(nil), **roles.call(boom))

      expect { trainer.start_combat }.to raise_error(NoMethodError, 'crash in the loop')

      expect(runs).to eq(3)
      expect(trainer.running).to be(false)
    end
  end

  it 'is false when empty_hands raises before the loop starts, and after_combat does not fire' do
    trainer = trainer_with(game_state: game_state_at(nil), processes: [finishes_stow])
    trainer.instance_variable_set(:@equipment_manager, double('EquipmentManager'))
    allow(trainer.instance_variable_get(:@equipment_manager)).to receive(:empty_hands).and_raise(StandardError, 'empty_hands failed')
    running_at_after_combat = after_combat_recorder

    expect { trainer.start_combat }.to raise_error(StandardError, 'empty_hands failed')

    expect(trainer.running).to be(false)
    expect(running_at_after_combat).to be_empty
  end

  it "is false once the script's thread is killed while the loop is paused (;kill), though the loop never finished" do
    trainer = trainer_with(game_state: game_state_at(nil), processes: [finishes_stow])
    paused = Queue.new
    allow(trainer).to receive(:pause) do
      paused << true
      sleep
    end
    combat_thread = Thread.new { trainer.start_combat }
    paused.pop
    expect(trainer.running).to be(true)

    combat_thread.kill.join(5)

    expect(combat_thread).not_to be_alive
    expect(trainer.running).to be(false)
  end

  describe 'CombatTrainer#mark_finished' do
    it 'is private: other scripts cannot clear #running through $COMBAT_TRAINER' do
      expect(CombatTrainer.private_method_defined?(:mark_finished)).to be(true)
    end

    it 'turns #running false on a running CombatTrainer, and again on a second call' do
      trainer = trainer_with(game_state: game_state_at(nil), processes: [])

      expect(trainer.send(:mark_finished)).to be(false)
      expect(trainer.running).to be(false)
      expect(trainer.send(:mark_finished)).to be(false)
      expect(trainer.running).to be(false)
    end

    it 'leaves #running false, not nil, on a CombatTrainer whose setup never ran' do
      trainer = CombatTrainer.allocate

      trainer.send(:mark_finished)

      expect(trainer.running).to be(false)
    end
  end
end

# ===========================================================================
# CombatTrainer while #initialize is still building it
#
# Building a CombatTrainer takes 4-12 s in game (median 5.3 s over 730 real
# starts: empty_hands, the stance, GameState, opening containers, the gear
# set). It used to set $COMBAT_TRAINER only once .new had returned, and #setup
# set @stop back to false, so a stop sent in that window reached nil or the
# previous run's instance and was lost: the new run hunted on.
#
# The examples build a real CombatTrainer through its real #initialize,
# #set_args and #setup. EquipmentManager, GameState, SafetyProcess and the
# combat processes are stand-ins; `during` maps a construction step to a block
# run the first time that step comes, so an example can send a stop or read
# the handle there.
# The setup stand-in records the clean-up step of every tick and finishes each
# clean-up step in one tick, as SetupProcess does once no creature is left.
# ===========================================================================
RSpec.describe 'CombatTrainer while #initialize is still building it' do
  # Construction step => block run at that step, the first time only
  # (start_combat empties the hands again).
  let(:during) { {} }
  # The clean-up step (nil: still hunting) each tick's processes ran at.
  let(:ticks_at) { [] }
  # The previous run's CombatTrainer, finished: the handle before this run.
  let(:previous_run) { CombatTrainer.allocate.tap { |trainer| trainer.instance_variable_set(:@running, false) } }

  before(:each) do
    CombatTrainer.registered_plugins.clear
    @debug_mode_ct = $debug_mode_ct
    allow(Script).to receive(:running?).and_return(false)
    $test_settings = OpenStruct.new(default_stance: '100 0 80', combat_trainer_loop_tick: 0, storage_containers: [])
    steps = during
    equipment_manager = double('EquipmentManager')
    allow(equipment_manager).to receive(:empty_hands) { steps.delete(:empty_hands)&.call }
    allow(equipment_manager).to receive(:wear_equipment_set?) { steps.delete(:wear_equipment_set?)&.call }
    allow(EquipmentManager).to receive(:new) do
      steps.delete(:equipment_manager_new)&.call
      equipment_manager
    end
    allow(DRC).to receive(:bput).with('stance set 100 0 80', 'Setting your') { steps.delete(:stance)&.call }
    allow(DRCA).to receive(:parse_regalia).and_return([])
    allow(GameState).to receive(:new) do
      steps.delete(:game_state_new)&.call
      GameState.allocate.tap { |state| state.instance_variable_set(:@clean_up_step, nil) }
    end
    allow(SafetyProcess).to receive(:new).and_return(double('SafetyProcess', execute: nil))
    recorded = ticks_at
    cleaner = Object.new
    cleaner.define_singleton_method(:execute) do |game_state|
      recorded << game_state.clean_up_step
      game_state.next_clean_up_step if game_state.cleaning_up? && !game_state.done_cleaning_up?
      false
    end
    allow(SetupProcess).to receive(:new).and_return(cleaner)
    allow(LootProcess).to receive(:new).and_return(double('LootProcess', execute: false, at_box_limit?: false))
    [SpellProcess, PetProcess, AbilityProcess, TrainerProcess, AttackProcess].each do |process_class|
      allow(process_class).to receive(:new).and_return(double(process_class.name, execute: false))
    end
    $COMBAT_TRAINER = previous_run
  end

  after(:each) do
    CombatTrainer.registered_plugins.clear
    $debug_mode_ct = @debug_mode_ct
    $COMBAT_TRAINER = nil
  end

  # Runs the real start_combat on a built trainer, its pause bounded: a loop
  # that never ends fails the example instead of hanging it.
  def run_combat(trainer)
    ticks = 0
    allow(trainer).to receive(:pause) { raise 'the combat loop never ended' if (ticks += 1) > 50 }
    allow(trainer).to receive(:waitrt?)
    trainer.start_combat
  end

  # Each step of #initialize an example can act at, and when it comes.
  construction_steps = {
    equipment_manager_new: 'as EquipmentManager is built, before #setup',
    empty_hands: 'while it empties its hands, before #setup',
    stance: "while #setup sets the stance, before #setup's resets used to run",
    game_state_new: 'while #setup builds the GameState',
    wear_equipment_set?: 'while it wears the gear set, after #setup'
  }.freeze

  describe '$COMBAT_TRAINER and #running' do
    construction_steps.each do |step, moment|
      it "is the new CombatTrainer with #running false, not the previous run's, #{moment}" do
        seen = []
        during[step] = -> { seen << [$COMBAT_TRAINER, $COMBAT_TRAINER.running] }

        trainer = CombatTrainer.new

        expect(seen.size).to eq(1)
        expect(seen.first.first).to equal(trainer)
        expect(seen.first.last).to be(false)
        expect(trainer.running).to be(true)
      end
    end

    it 'answers get_process with nil, not an error, until #setup has built the processes' do
      seen = []
      during[:empty_hands] = -> { seen << $COMBAT_TRAINER.get_process('loot') }

      trainer = CombatTrainer.new

      expect(seen).to eq([nil])
      expect(trainer.get_process('loot')).not_to be_nil
    end

    it 'is running already when after_initialize fires, as before' do
      running_at_after_initialize = []
      plugin = Object.new
      plugin.define_singleton_method(:after_initialize) { |trainer| running_at_after_initialize << trainer.running }
      CombatTrainer.register_plugin(plugin)

      CombatTrainer.new

      expect(running_at_after_initialize).to eq([true])
    end
  end

  describe 'a stop sent while it is being built' do
    construction_steps.each do |step, moment|
      it "is kept, and the clean-up starts before the first tick, with the kill step for a bare stop, #{moment}" do
        during[step] = -> { $COMBAT_TRAINER.stop }
        trainer = CombatTrainer.new

        run_combat(trainer)

        expect(previous_run.instance_variable_get(:@stop)).to be_nil
        expect(ticks_at).to eq(%w[kill clear_magic dismiss_pet stow])
        expect(trainer.running).to be(false)
      end

      it "is kept with its emergency, so the clean-up skips the kill, #{moment}" do
        during[step] = -> { $COMBAT_TRAINER.stop(emergency: true) }
        trainer = CombatTrainer.new

        run_combat(trainer)

        expect(ticks_at).to eq(%w[clear_magic dismiss_pet stow])
        expect(trainer.running).to be(false)
      end
    end

    it 'still skips the kill when a bare stop follows a stop(emergency: true) sent before #setup' do
      during[:empty_hands] = -> { $COMBAT_TRAINER.stop(emergency: true) }
      during[:wear_equipment_set?] = -> { $COMBAT_TRAINER.stop }
      trainer = CombatTrainer.new

      run_combat(trainer)

      expect(ticks_at).to eq(%w[clear_magic dismiss_pet stow])
    end
  end

  it 'starts the clean-up before the first tick when a before_combat plugin sends the stop' do
    stopper = Object.new
    stopper.define_singleton_method(:before_combat) { |trainer, _game_state| trainer.stop }
    CombatTrainer.register_plugin(stopper)
    trainer = CombatTrainer.new

    run_combat(trainer)

    expect(ticks_at).to eq(%w[kill clear_magic dismiss_pet stow])
    expect(trainer.running).to be(false)
  end

  it 'hunts on its first tick when no stop came while it was being built' do
    breaker = Object.new
    breaker.define_singleton_method(:combat_tick) { |_trainer, _game_state, counter:| :break if counter == 2 }
    CombatTrainer.register_plugin(breaker)
    trainer = CombatTrainer.new

    run_combat(trainer)

    expect(ticks_at).to eq([nil, nil])
    expect(trainer.running).to be(false)
  end
end

# ===========================================================================
# AbilityProcess room-effect (warhorn/egg) cooldown seam
# ===========================================================================
RSpec.describe 'AbilityProcess room-effect cooldown seam' do
  before(:each) do
    CombatTrainer.registered_plugins.clear
    # UserVars is shared across examples; reset it so each example starts from a
    # known state and the built-in-timer branch is exercised only when set.
    UserVars.warhorn = nil
    allow(DRC).to receive(:message)
    allow(Room).to receive(:current).and_return(double('room', id: 4242))
  end

  after(:each) do
    CombatTrainer.registered_plugins.clear
  end

  describe '#room_effect_on_cooldown?' do
    context 'with no plugin registered (built-in per-character timer)' do
      it 'is on cooldown when the last use was under 600s ago' do
        instance = build_ability_process
        UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 599 }

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(true)
      end

      it 'is off cooldown when the last use was over 600s ago' do
        instance = build_ability_process
        UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(false)
      end

      it 'treats exactly 600s since last use as still on cooldown (boundary)' do
        instance = build_ability_process
        # Freeze the clock so the boundary is exact; with a live clock the check
        # instant drifts microseconds past 600s and the case is unobservable.
        frozen = Time.now
        allow(Time).to receive(:now).and_return(frozen)
        UserVars.warhorn = { 'last_warhorn_or_egg' => frozen - 600 }

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(true)
      end
    end

    context 'with a plugin answering the decision hook' do
      it 'uses the plugin true answer and never consults the built-in timer' do
        instance = build_ability_process
        CombatTrainer.register_plugin(RecordingPlugin.new(return_value: true))
        # UserVars.warhorn is nil here (reset in before(:each)); if the built-in
        # branch ran it would raise on nil, proving the plugin short-circuits it.
        UserVars.warhorn = nil

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(true)
      end

      it 'uses the plugin false answer even when the built-in timer would block' do
        instance = build_ability_process
        UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now }
        CombatTrainer.register_plugin(RecordingPlugin.new(return_value: false))

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(false)
      end

      it 'falls back to the built-in timer when the plugin returns nil' do
        instance = build_ability_process
        UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }
        CombatTrainer.register_plugin(RecordingPlugin.new(return_value: nil))

        expect(instance.send(:room_effect_on_cooldown?, 4242)).to be(false)
      end

      it 'forwards the current room id to the plugin as a keyword' do
        instance = build_ability_process
        plugin = RecordingPlugin.new(return_value: true)
        CombatTrainer.register_plugin(plugin)

        instance.send(:room_effect_on_cooldown?, 4242)

        expect(plugin.calls).to eq([[:warhorn_cooldown_active?, { room_id: 4242 }]])
      end
    end
  end

  describe '#record_room_effect' do
    it 'refreshes the built-in per-character timer to now' do
      instance = build_ability_process
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 5000 }

      instance.send(:record_room_effect, 4242, 'egg')

      expect(UserVars.warhorn['last_warhorn_or_egg']).to be_within(2).of(Time.now)
    end

    it 'notifies plugins of the application with room id and type' do
      instance = build_ability_process
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now }
      plugin = RecordingPlugin.new
      CombatTrainer.register_plugin(plugin)

      instance.send(:record_room_effect, 4242, 'warhorn')

      expect(plugin.calls).to eq([[:warhorn_applied, { room_id: 4242, type: 'warhorn' }]])
    end
  end

  describe '#use_warhorn_or_egg' do
    it 'skips use and does not rotate when the room effect is on cooldown' do
      instance = build_ability_process(warhorn_or_egg: %w[egg warhorn])
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now }

      expect(instance).not_to receive(:use_egg?)

      instance.send(:use_warhorn_or_egg, build_game_state)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[egg warhorn])
    end

    it 'applies an egg, records the effect, and rotates on success' do
      instance = build_ability_process(warhorn_or_egg: %w[egg warhorn])
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }
      allow(instance).to receive(:use_egg?).and_return(true)
      plugin = RecordingPlugin.new
      CombatTrainer.register_plugin(plugin)

      instance.send(:use_warhorn_or_egg, build_game_state)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[warhorn egg])
      # The plugin is also polled for the cooldown decision (it defers with nil);
      # what matters here is that the successful application was recorded.
      expect(plugin.calls).to include([:warhorn_applied, { room_id: 4242, type: 'egg' }])
    end

    it 'rotates without recording the effect when application fails' do
      instance = build_ability_process(warhorn_or_egg: %w[egg warhorn])
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }
      allow(instance).to receive(:use_egg?).and_return(false)
      plugin = RecordingPlugin.new
      CombatTrainer.register_plugin(plugin)

      instance.send(:use_warhorn_or_egg, build_game_state)

      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[warhorn egg])
      expect(plugin.calls.select { |call| call.first == :warhorn_applied }).to be_empty
    end

    it 'routes a warhorn rotation entry through use_warhorn?' do
      instance = build_ability_process(warhorn_or_egg: %w[warhorn egg])
      UserVars.warhorn = { 'last_warhorn_or_egg' => Time.now - 601 }
      game_state = build_game_state
      allow(instance).to receive(:use_warhorn?).with(game_state).and_return(true)

      instance.send(:use_warhorn_or_egg, game_state)

      expect(instance).to have_received(:use_warhorn?).with(game_state)
      expect(instance.instance_variable_get(:@warhorn_or_egg)).to eq(%w[egg warhorn])
    end
  end
end

# ===================================================================
# GameState#sort_by_rate_then_rank
#
# The shared ordering primitive behind every "what do I train next"
# decision: dance skill selection, offhand aiming/doublestrike/whirlwind
# skill selection, and SetupProcess weapon rotation. A regression here
# silently starves low-rank skills, which is the exact failure mode the
# rank tiebreaker exists to prevent.
# ===================================================================
RSpec.describe 'GameState#sort_by_rate_then_rank' do
  before(:each) { ct_setup }

  # sort_by_rate_then_rank reads nothing but its arguments and DRSkill,
  # so a bare allocate with no ivars is enough.
  let(:game_state) { GameState.allocate }

  # Give each skill an explicit learning rate and rank so the ordering
  # assertions below never depend on harness defaults.
  def stub_skills(rates: {}, ranks: {})
    allow(DRSkill).to receive(:getxp) { |skill| rates.fetch(skill, 0) }
    allow(DRSkill).to receive(:getrank) { |skill| ranks.fetch(skill, 0) }
  end

  it 'orders by learning rate ascending, lowest rate first' do
    stub_skills(rates: { 'Small Edged' => 30, 'Large Edged' => 5, 'Staves' => 17 })
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged', 'Staves']))
      .to eq(['Large Edged', 'Staves', 'Small Edged'])
  end

  it 'breaks a rate tie by rank ascending, so low-rank skills are not starved' do
    stub_skills(
      rates: { 'Small Edged' => 10, 'Large Edged' => 10 },
      ranks: { 'Small Edged' => 500, 'Large Edged' => 50 }
    )
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged']))
      .to eq(['Large Edged', 'Small Edged'])
  end

  it 'prefers a prioritized skill over a non-prioritized one at the same rate' do
    stub_skills(
      rates: { 'Small Edged' => 10, 'Large Edged' => 10 },
      ranks: { 'Small Edged' => 50, 'Large Edged' => 500 }
    )
    # Large Edged has the worse rank but is prioritized, so it must still win.
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged'], ['Large Edged']))
      .to eq(['Large Edged', 'Small Edged'])
  end

  it 'does not let priority override a lower learning rate' do
    stub_skills(rates: { 'Small Edged' => 5, 'Large Edged' => 25 })
    # Rate is the primary key -- priority only breaks ties within a rate.
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged'], ['Large Edged']))
      .to eq(['Small Edged', 'Large Edged'])
  end

  it 'ranks two prioritized skills against each other by rank' do
    stub_skills(
      rates: { 'Small Edged' => 10, 'Large Edged' => 10 },
      ranks: { 'Small Edged' => 500, 'Large Edged' => 50 }
    )
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged'], ['Small Edged', 'Large Edged']))
      .to eq(['Large Edged', 'Small Edged'])
  end

  it 'returns a new array and does not mutate the caller argument' do
    stub_skills(rates: { 'Small Edged' => 30, 'Large Edged' => 5 })
    skills = ['Small Edged', 'Large Edged']
    result = game_state.sort_by_rate_then_rank(skills)

    expect(result).not_to equal(skills)
    expect(skills).to eq(['Small Edged', 'Large Edged'])
  end

  it 'returns an empty array for empty input rather than raising' do
    stub_skills
    expect(game_state.sort_by_rate_then_rank([])).to eq([])
  end

  it 'ignores a priority entry that is not among the skills being sorted' do
    stub_skills(rates: { 'Small Edged' => 5, 'Large Edged' => 25 })
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged'], ['Bow']))
      .to eq(['Small Edged', 'Large Edged'])
  end

  it 'treats a mindlocked skill (34) as the least attractive by rate' do
    stub_skills(rates: { 'Small Edged' => 34, 'Large Edged' => 33 })
    expect(game_state.sort_by_rate_then_rank(['Small Edged', 'Large Edged']).first)
      .to eq('Large Edged')
  end
end

# ===================================================================
# GameState aim and dance queues
#
# Both queues are refilled from configured YAML arrays and drained with
# shift. Because the refill uses a shallow dup, a shift that reached the
# source array would permanently destroy the user's configured actions
# for the rest of the session.
# ===================================================================
RSpec.describe 'GameState aim and dance queues' do
  before(:each) { ct_setup }

  def build_queue_state(**overrides)
    gs = GameState.allocate
    defaults = {
      current_weapon_skill: 'Bow',
      aim_queue: [],
      dance_queue: [],
      aim_fillers: { 'Bow' => %w[appraise analyze] },
      aim_fillers_stealth: nil,
      dance_actions: %w[bob weave circle],
      dance_actions_stealth: nil,
      combat_training_abilities_target: 0
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  # use_stealth? is `Stealth xp < @combat_training_abilities_target`, so a
  # target of 0 keeps stealth off and a high target turns it on.
  before(:each) { allow(DRSkill).to receive(:getxp).and_return(10) }

  describe '#set_aim_queue' do
    it 'fills the queue from aim_fillers for the current weapon skill' do
      gs = build_queue_state
      gs.set_aim_queue
      expect(gs.instance_variable_get(:@aim_queue)).to eq(%w[appraise analyze])
    end

    it 'draining the queue does not mutate the configured aim_fillers array' do
      fillers = { 'Bow' => %w[appraise analyze] }
      gs = build_queue_state(aim_fillers: fillers)
      gs.set_aim_queue
      gs.next_aim_action
      gs.next_aim_action

      expect(gs.done_aiming?).to be true
      expect(fillers['Bow']).to eq(%w[appraise analyze])
    end

    it 'refills from the stealth fillers when stealth is being trained' do
      gs = build_queue_state(
        aim_fillers_stealth: { 'Bow' => %w[hide] },
        combat_training_abilities_target: 34
      )
      gs.set_aim_queue
      expect(gs.instance_variable_get(:@aim_queue)).to eq(%w[hide])
    end

    it 'uses the normal fillers when stealth has no entry for the weapon skill' do
      gs = build_queue_state(
        aim_fillers_stealth: { 'Slings' => %w[hide] },
        combat_training_abilities_target: 34
      )
      gs.set_aim_queue
      expect(gs.instance_variable_get(:@aim_queue)).to eq(%w[appraise analyze])
    end

    # Asymmetry worth pinning: unlike set_dance_queue, set_aim_queue has no
    # "return unless empty" guard, so calling it mid-queue discards whatever
    # aim actions were still pending.
    it 'discards pending actions when called again before the queue drains' do
      gs = build_queue_state
      gs.set_aim_queue
      gs.next_aim_action
      expect(gs.instance_variable_get(:@aim_queue)).to eq(%w[analyze])

      gs.set_aim_queue
      expect(gs.instance_variable_get(:@aim_queue)).to eq(%w[appraise analyze])
    end
  end

  describe '#next_aim_action / #done_aiming? / #clear_aim_queue' do
    it 'drains the queue in order and reports done only when empty' do
      gs = build_queue_state
      gs.set_aim_queue

      expect(gs.done_aiming?).to be false
      expect(gs.next_aim_action).to eq('appraise')
      expect(gs.done_aiming?).to be false
      expect(gs.next_aim_action).to eq('analyze')
      expect(gs.done_aiming?).to be true
    end

    it 'returns nil from next_aim_action once drained' do
      gs = build_queue_state(aim_fillers: { 'Bow' => [] })
      gs.set_aim_queue
      expect(gs.next_aim_action).to be_nil
    end

    it 'clear_aim_queue empties a partially drained queue' do
      gs = build_queue_state
      gs.set_aim_queue
      gs.next_aim_action
      gs.clear_aim_queue
      expect(gs.done_aiming?).to be true
    end
  end

  describe '#set_dance_queue' do
    it 'fills the queue from the configured dance actions' do
      gs = build_queue_state
      gs.set_dance_queue
      expect(gs.instance_variable_get(:@dance_queue)).to eq(%w[bob weave circle])
    end

    # The guard set_aim_queue lacks: a mid-queue refill must be a no-op so
    # the dance rotation is not restarted from the top on every tick.
    it 'is a no-op when the queue still has actions pending' do
      gs = build_queue_state
      gs.set_dance_queue
      gs.next_dance_action

      gs.set_dance_queue
      expect(gs.instance_variable_get(:@dance_queue)).to eq(%w[weave circle])
    end

    it 'refills once the queue has fully drained' do
      gs = build_queue_state
      gs.set_dance_queue
      3.times { gs.next_dance_action }

      gs.set_dance_queue
      expect(gs.instance_variable_get(:@dance_queue)).to eq(%w[bob weave circle])
    end

    it 'draining the queue does not mutate the configured dance_actions array' do
      actions = %w[bob weave circle]
      gs = build_queue_state(dance_actions: actions)
      gs.set_dance_queue
      3.times { gs.next_dance_action }

      expect(actions).to eq(%w[bob weave circle])
    end

    it 'uses the stealth dance actions when stealth is being trained' do
      gs = build_queue_state(
        dance_actions_stealth: %w[hide],
        combat_training_abilities_target: 34
      )
      gs.set_dance_queue
      expect(gs.instance_variable_get(:@dance_queue)).to eq(%w[hide])
    end

    it 'falls back to normal dance actions when the stealth list is empty' do
      gs = build_queue_state(
        dance_actions_stealth: [],
        combat_training_abilities_target: 34
      )
      gs.set_dance_queue
      expect(gs.instance_variable_get(:@dance_queue)).to eq(%w[bob weave circle])
    end

    it 'returns nil from next_dance_action when the queue is empty' do
      expect(build_queue_state.next_dance_action).to be_nil
    end
  end

  # A profile that sets dance_actions blank gives nil (the code has no fallback list).
  describe '#set_dance_queue with no dance actions or an odd setting' do
    it 'leaves an empty queue when dance_actions is nil, so next_dance_action is nil' do
      gs = build_queue_state(dance_actions: nil)

      gs.set_dance_queue

      expect(gs.instance_variable_get(:@dance_queue)).to eq([])
      expect(gs.next_dance_action).to be_nil
    end

    it 'can be called again after a nil dance_actions without raising' do
      gs = build_queue_state(dance_actions: nil)
      gs.set_dance_queue

      expect { gs.set_dance_queue }.not_to raise_error
      expect(gs.next_dance_action).to be_nil
    end

    it 'leaves an empty queue when dance_actions is empty' do
      gs = build_queue_state(dance_actions: [])

      gs.set_dance_queue

      expect(gs.next_dance_action).to be_nil
    end

    it 'leaves an empty queue when both the stealth and the normal lists are empty' do
      gs = build_queue_state(dance_actions: [], dance_actions_stealth: [], combat_training_abilities_target: 34)

      gs.set_dance_queue

      expect(gs.next_dance_action).to be_nil
    end

    it 'queues a single dance action written as a scalar' do
      gs = build_queue_state(dance_actions: 'bob')

      gs.set_dance_queue

      expect(gs.next_dance_action).to eq('bob')
      expect(gs.next_dance_action).to be_nil
    end

    it 'queues a single stealth dance action written as a scalar' do
      gs = build_queue_state(dance_actions_stealth: 'hide', combat_training_abilities_target: 34)

      gs.set_dance_queue

      expect(gs.next_dance_action).to eq('hide')
    end
  end
end

# ===================================================================
# GameState charged maneuvers
#
# Maneuvers share a per-character cooldown, and @cooldown_timers stores
# the future ready-time rather than the start time. Off-by-one handling
# here either wastes maneuvers or spams ones still on cooldown.
# ===================================================================
RSpec.describe 'GameState charged maneuvers' do
  before(:each) { ct_setup }

  def build_maneuver_state(**overrides)
    gs = GameState.allocate
    defaults = {
      use_charged_maneuvers: true,
      charged_maneuvers: {},
      cooldown_timers: {},
      currently_whirlwinding: false,
      prioritize_maneuver_doublestrike: false,
      doublestrike_trainables: [],
      current_weapon_skill: 'Small Edged',
      rush_shield: nil,
      rush_engage_only: false
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  describe '#charged_maneuver_off_cooldown?' do
    it 'treats a nil maneuver as not off cooldown' do
      expect(build_maneuver_state.charged_maneuver_off_cooldown?(nil)).to be false
    end

    it 'is off cooldown when the maneuver has no recorded timer' do
      expect(build_maneuver_state.charged_maneuver_off_cooldown?('Vault Kick')).to be true
    end

    it 'is on cooldown while the stored ready-time is in the future' do
      gs = build_maneuver_state(cooldown_timers: { 'vault kick' => Time.now + 60 })
      expect(gs.charged_maneuver_off_cooldown?('Vault Kick')).to be false
    end

    it 'is off cooldown once the stored ready-time has passed' do
      gs = build_maneuver_state(cooldown_timers: { 'vault kick' => Time.now - 1 })
      expect(gs.charged_maneuver_off_cooldown?('Vault Kick')).to be true
    end

    # The timer keys are downcased on write, so lookup must downcase too --
    # otherwise every maneuver reads as "no timer" and fires every tick.
    it 'matches the stored timer case-insensitively' do
      gs = build_maneuver_state(cooldown_timers: { 'vault kick' => Time.now + 60 })
      expect(gs.charged_maneuver_off_cooldown?('VAULT KICK')).to be false
    end
  end

  describe '#determine_charged_maneuver' do
    it 'returns nil when charged maneuvers are disabled' do
      gs = build_maneuver_state(
        use_charged_maneuvers: false,
        charged_maneuvers: { 'Small Edged' => 'Vault Kick' }
      )
      expect(gs.determine_charged_maneuver).to be_nil
    end

    it 'picks the maneuver configured for the current weapon skill' do
      gs = build_maneuver_state(charged_maneuvers: { 'Small Edged' => 'Vault Kick' })
      expect(gs.determine_charged_maneuver).to eq('Vault Kick')
    end

    it 'returns nil when nothing is configured for the current weapon skill' do
      gs = build_maneuver_state(charged_maneuvers: { 'Bow' => 'Precision' })
      expect(gs.determine_charged_maneuver).to be_nil
    end

    it 'prefers Dual Wield over the weapon-skill maneuver while whirlwinding' do
      gs = build_maneuver_state(
        currently_whirlwinding: true,
        charged_maneuvers: { 'Dual Wield' => 'Twin Hammerfists', 'Small Edged' => 'Vault Kick' }
      )
      expect(gs.determine_charged_maneuver).to eq('Twin Hammerfists')
    end

    it 'does not pick Dual Wield while whirlwinding with a twohanded weapon' do
      gs = build_maneuver_state(
        currently_whirlwinding: true,
        current_weapon_skill: 'Twohanded Edged',
        charged_maneuvers: { 'Dual Wield' => 'Twin Hammerfists', 'Twohanded Edged' => 'Vault Kick' }
      )
      expect(gs.determine_charged_maneuver).to eq('Vault Kick')
    end

    it 'falls back to the weapon-skill maneuver when Dual Wield is on cooldown' do
      gs = build_maneuver_state(
        currently_whirlwinding: true,
        charged_maneuvers: { 'Dual Wield' => 'Twin Hammerfists', 'Small Edged' => 'Vault Kick' },
        cooldown_timers: { 'twin hammerfists' => Time.now + 60 }
      )
      expect(gs.determine_charged_maneuver).to eq('Vault Kick')
    end

    it 'falls back to a shield rush when the weapon maneuver is on cooldown' do
      $left_hand = nil
      gs = build_maneuver_state(
        rush_shield: 'shield',
        charged_maneuvers: { 'Small Edged' => 'Vault Kick', 'Shield Usage' => 'Shield Rush' },
        cooldown_timers: { 'vault kick' => Time.now + 60 }
      )
      expect(gs.determine_charged_maneuver).to eq('Shield Rush')
    end

    it 'does not shield rush when the offhand is occupied' do
      $left_hand = 'parry stick'
      gs = build_maneuver_state(
        rush_shield: 'shield',
        charged_maneuvers: { 'Small Edged' => 'Vault Kick', 'Shield Usage' => 'Shield Rush' },
        cooldown_timers: { 'vault kick' => Time.now + 60 }
      )
      expect(gs.determine_charged_maneuver).to be_nil
    end

    it 'does not shield rush while training an aimed weapon skill' do
      $left_hand = nil
      gs = build_maneuver_state(
        current_weapon_skill: 'Bow',
        rush_shield: 'shield',
        charged_maneuvers: { 'Shield Usage' => 'Shield Rush' }
      )
      expect(gs.determine_charged_maneuver).to be_nil
    end

    it 'does not shield rush when rush is configured for engagement only' do
      $left_hand = nil
      gs = build_maneuver_state(
        rush_shield: 'shield',
        rush_engage_only: true,
        charged_maneuvers: { 'Shield Usage' => 'Shield Rush' }
      )
      expect(gs.determine_charged_maneuver).to be_nil
    end

    it 'returns nil when every configured maneuver is on cooldown' do
      $left_hand = nil
      gs = build_maneuver_state(
        rush_shield: 'shield',
        charged_maneuvers: { 'Small Edged' => 'Vault Kick', 'Shield Usage' => 'Shield Rush' },
        cooldown_timers: { 'vault kick' => Time.now + 60, 'shield rush' => Time.now + 60 }
      )
      expect(gs.determine_charged_maneuver).to be_nil
    end
  end
end

# ===================================================================
# GameState thrown-weapon verbs
#
# Picking the wrong verb either wastes the throw or loses the weapon:
# a bound weapon must be invoked back rather than picked up off the
# floor, and a lodging weapon must be lobbed rather than thrown.
# ===================================================================
RSpec.describe 'GameState thrown-weapon verbs' do
  before(:each) { ct_setup }

  def build_thrown_state(bound: false, lodges: false, **overrides)
    gs = GameState.allocate
    item = OpenStruct.new(bound: bound, lodges: lodges, swappable: false)
    equipment_manager = double('EquipmentManager')
    allow(equipment_manager).to receive(:item_by_desc).and_return(item)

    defaults = {
      current_weapon_skill: 'Light Thrown',
      weapons_to_train: { 'Light Thrown' => 'javelin' },
      attack_overrides: {},
      use_weak_attacks: false,
      equipment_manager: equipment_manager
    }
    defaults.merge(overrides).each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
    gs
  end

  describe '#thrown_attack_verb' do
    it 'hurls a bound weapon' do
      expect(build_thrown_state(bound: true).thrown_attack_verb).to eq('hurl')
    end

    it 'lobs a lodging weapon' do
      expect(build_thrown_state(lodges: true).thrown_attack_verb).to eq('lob')
    end

    it 'throws a weapon that is neither bound nor lodging' do
      expect(build_thrown_state.thrown_attack_verb).to eq('throw')
    end

    it 'lobs a bound weapon when weak attacks are enabled' do
      # Weak attacks must beat the bound-weapon hurl so mindstate stays low.
      expect(build_thrown_state(bound: true, use_weak_attacks: true).thrown_attack_verb).to eq('lob')
    end

    it 'prefers a configured attack override over every other verb' do
      gs = build_thrown_state(bound: true, attack_overrides: { 'Light Thrown' => 'sling' })
      expect(gs.thrown_attack_verb).to eq('sling')
    end

    # A weapon the equipment manager does not know about is assumed to lodge,
    # so it is lobbed rather than thrown out of reach.
    it 'treats an unknown weapon as lodging' do
      gs = build_thrown_state
      equipment_manager = double('EquipmentManager')
      allow(equipment_manager).to receive(:item_by_desc).and_return(nil)
      gs.instance_variable_set(:@equipment_manager, equipment_manager)
      expect(gs.thrown_attack_verb).to eq('lob')
    end
  end

  describe '#thrown_retrieve_verb' do
    it 'invokes a bound weapon back to hand' do
      expect(build_thrown_state(bound: true).thrown_retrieve_verb).to eq('invoke')
    end

    it 'picks an unbound weapon up by name' do
      expect(build_thrown_state.thrown_retrieve_verb).to eq('get my javelin')
    end

    it 'picks an unknown weapon up by name rather than invoking it' do
      gs = build_thrown_state
      equipment_manager = double('EquipmentManager')
      allow(equipment_manager).to receive(:item_by_desc).and_return(nil)
      gs.instance_variable_set(:@equipment_manager, equipment_manager)
      expect(gs.thrown_retrieve_verb).to eq('get my javelin')
    end
  end
end

# ===================================================================
# GameState action counter
#
# @action_count drives skill_done? when ignore_weapon_mindstate is set,
# so drift here changes how long a weapon is trained.
# ===================================================================
RSpec.describe 'GameState action counter' do
  before(:each) { ct_setup }

  def build_counter_state(action_count: 0)
    gs = GameState.allocate
    gs.instance_variable_set(:@action_count, action_count)
    gs
  end

  it 'increments by one by default' do
    gs = build_counter_state
    gs.action_taken
    expect(gs.action_count).to eq(1)
  end

  it 'increments by an explicit count' do
    gs = build_counter_state
    gs.action_taken(5)
    expect(gs.action_count).to eq(5)
  end

  it 'accumulates across repeated calls' do
    gs = build_counter_state
    3.times { gs.action_taken }
    gs.action_taken(2)
    expect(gs.action_count).to eq(5)
  end

  it 'reduces by an explicit count' do
    gs = build_counter_state(action_count: 10)
    gs.action_reduce(4)
    expect(gs.action_count).to eq(6)
  end

  # Nothing clamps the counter, so an over-reduction goes negative and
  # silently extends training past the configured target_action_count.
  it 'goes negative when reduced below zero' do
    gs = build_counter_state(action_count: 1)
    gs.action_reduce(3)
    expect(gs.action_count).to eq(-2)
  end

  it 'resets to zero regardless of the accumulated count' do
    gs = build_counter_state(action_count: 42)
    gs.reset_action_count
    expect(gs.action_count).to eq(0)
  end
end

# ===================================================================
# LootProcess -- necromancer ritual corpse targeting
#
# Rituals used to be aimed at the bare noun from DRRoom.dead_npcs, which
# is ambiguous the moment two same-noun corpses share a room. Unless an
# example says otherwise the room below holds two 'rat' corpses that
# differ only by id, so a command built from the noun could not tell
# them apart:
# every perform/butcher must address the selected corpse by '#<id>'.
# Only the operator-facing diagnostics still name the corpse, falling
# back to the noun when the creature has no name yet.
# ===================================================================
RSpec.describe LootProcess do
  before(:each) do
    ct_setup
    DRStats.guild = 'Necromancer'
    Lich::DragonRealms::Creature._set_room([selected_corpse, other_corpse])
    allow(DRC).to receive(:bput) { |command, *_matchers| record_bput(command) }
    allow(DRC).to receive(:message)
  end

  # Same noun, different ids -- the whole point of the id targeting.
  let(:selected_corpse) { Lich::DragonRealms::CreatureInstance.new(111, 'rat', 'a giant rat', dead: true) }
  let(:other_corpse) { Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true) }

  let(:rituals) do
    {
      'preserve'  => 'suspending the corpse in unnatural stasis',
      'harvest'   => 'a few quick, precise motions with your ritual knife',
      'dissect'   => 'Using your knife as a probe',
      'consume'   => 'a few quick, precise cuts with your ritual knife',
      'arise'     => 'carefully carve a ritual design across a handspan of its body',
      'construct' => 'Rituals do not work upon constructs',
      'butcher'   => 'Making several deep cuts with your knife',
      'failures'  => ['You do not have the knowledge required to perform this ritual']
    }
  end

  # Commands the script sent, in order, so each example can assert both
  # what was targeted and that the noun never leaked into a command.
  let(:sent_commands) { [] }
  # Per-command canned game responses; anything unlisted answers with the
  # matching ritual message so the happy path runs to completion.
  let(:bput_responses) { {} }

  def record_bput(command)
    sent_commands << command
    return bput_responses[command] if bput_responses.key?(command)

    case command
    when /^perform preserve/ then rituals['preserve']
    when /^perform butcher/  then rituals['butcher']
    when /^perform dissect/  then rituals['dissect']
    when /^perform arise/    then rituals['arise']
    else 'Roundtime'
    end
  end

  def perform_commands
    sent_commands.grep(/^perform /)
  end

  def build_necro_loot(**overrides)
    lp = LootProcess.allocate
    defaults = {
      rituals: rituals, last_ritual: nil, ritual_type: 'butcher',
      necro_corpse_priority: 'heal', necro_heal: false,
      make_zombie: false, make_bonebug: false,
      redeemed: false, cycle_rituals: false, force_rituals: false,
      current_harvest_count: 0, necro_count: 0,
      dissect_and_butcher: true, butcher_count: 2, necro_store: false,
      corpses_in_use: {}, corpses_searched_by_others: {}, corpses_in_use_lock: Mutex.new,
      equipment_manager: double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil)
    }
    defaults.merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
    lp
  end

  def necro_game_state(construct: false)
    state = instance_double(GameState, necro_casting?: false, cfb_active?: false, cfw_active?: false,
                                weapon_name: 'javelin', weapon_skill: 'Polearms')
    allow(state).to receive(:construct?).and_return(construct)
    allow(state).to receive(:construct)
    allow(state).to receive(:prepare_nr=)
    allow(state).to receive(:prepare_cfb=)
    allow(state).to receive(:prepare_cfw=)
    allow(state).to receive(:prepare_consume=)
    state
  end

  describe '#check_rituals? with two same-noun corpses in the room' do
    it 'asks the creature registry for dead creatures' do
      build_necro_loot.check_rituals?(necro_game_state)

      expect(Lich::DragonRealms::Creature._in_room_filters).to include([:dead])
    end

    it 'targets preserve, every butcher and the final dissect at the selected corpse id' do
      build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: true, butcher_count: 2)
        .check_rituals?(necro_game_state)

      expect(perform_commands).to eq(
        [
          'perform preserve on #111',
          'perform butcher on #111',
          'perform butcher on #111',
          'perform dissect on #111'
        ]
      )
    end

    it 'never addresses a corpse by noun, nor the other same-noun corpse' do
      build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: true, butcher_count: 2)
        .check_rituals?(necro_game_state)

      expect(sent_commands.grep(/rat/)).to be_empty
      expect(sent_commands.grep(/#222/)).to be_empty
    end

    it 'targets the selected corpse id for a non-butcher ritual and its preserve' do
      # Mindstates full, so the configured ritual is skipped and only the
      # zombie-raising arise (with its preserve) runs.
      DRSkill._set_xp('First Aid', 34)
      DRSkill._set_xp('Thanatology', 34)

      build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false, make_zombie: true)
        .check_rituals?(necro_game_state)

      expect(perform_commands).to eq(['perform preserve on #111', 'perform arise on #111'])
    end

    it 'performs on the other corpse while another player is skinning the first' do
      build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false, corpses_in_use: { 111 => Time.now })
        .check_rituals?(necro_game_state)

      expect(perform_commands).to eq(['perform dissect on #222'])
    end

    it 'sends nothing when the room holds no corpse' do
      Lich::DragonRealms::Creature._set_room([])

      expect(build_necro_loot.check_rituals?(necro_game_state)).to be true
      expect(perform_commands).to be_empty
    end

    it 'skips a corpse the game state already knows is a construct' do
      game_state = necro_game_state(construct: true)

      expect(build_necro_loot.check_rituals?(game_state)).to be true
      expect(game_state).to have_received(:construct?).with('rat')
      expect(perform_commands).to be_empty
    end
  end

  describe 'wrong/missing corpse diagnostics' do
    it 'reports the corpse name and id when a perform misses its target' do
      bput_responses['perform dissect on #111'] = 'What were you referring to'

      build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false)
        .check_rituals?(necro_game_state)

      expect(DRC).to have_received(:message)
        .with("*** combat-trainer: dissect failed - wrong/missing corpse target (tried 'a giant rat' #111)")
    end

    it 'falls back to the noun when the corpse has no name yet' do
      nameless_corpse = Lich::DragonRealms::CreatureInstance.new(111, 'rat', nil, dead: true)
      Lich::DragonRealms::Creature._set_room([nameless_corpse, other_corpse])
      bput_responses['perform dissect on #111'] = 'What were you referring to'

      build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false)
        .check_rituals?(necro_game_state)

      expect(DRC).to have_received(:message)
        .with("*** combat-trainer: dissect failed - wrong/missing corpse target (tried 'rat' #111)")
    end

    it 'reports the corpse and skips the dissect when a butcher misses its target' do
      bput_responses['perform butcher on #111'] = 'I could not find what you were referring to'

      build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: true, butcher_count: 2)
        .check_rituals?(necro_game_state)

      expect(DRC).to have_received(:message)
        .with("*** combat-trainer: butcher failed - wrong/missing corpse target (tried 'a giant rat' #111)")
      expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
    end
  end

  # Which ritual a necromancer performs on a corpse, how the butcher loop ends,
  # and what check_rituals? tells dispose_body afterwards. Replies use the
  # ritual lines as data/base-spells.yaml ships them, picked against the
  # patterns each command is sent with, as DRC.bput picks them. The butcher,
  # exhausted and ruined lines are the script's own matcher text, not captured
  # game lines.
  describe 'necromancer ritual edges' do
    include GameLineFeed

    def self.shipped_rituals
      @shipped_rituals ||= YAML.load_file(File.expand_path('../data/base-spells.yaml', __dir__))['rituals'].freeze
    end

    let(:rituals) { self.class.shipped_rituals }

    # Answers each command with its line from +replies+ when listed (nil: no
    # line, as a bput timeout); "perform butcher" with the next of +butcher+
    # (none left: no line); any other "perform <ritual>" with that ritual's
    # shipped line. Stops a loop that never ends.
    def game_answers(replies: {}, butcher: [])
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent_commands << command
        raise "still sending after #{sent_commands.size} commands: #{sent_commands.inspect}" if sent_commands.size > 15

        reply = if replies.key?(command) then replies[command]
                elsif command.start_with?('perform butcher') then butcher.shift
                elsif (ritual = command[/\Aperform (\w+)/, 1]) then rituals[ritual]
                end
        game_reply(Array(reply), patterns)
      end
    end

    # A necro_game_state whose construct? answers from what construct has
    # been told, as GameState's own list does.
    def construct_learning_game_state
      constructs = []
      state = necro_game_state
      allow(state).to receive(:construct) { |noun| constructs << noun }
      allow(state).to receive(:construct?) { |noun| constructs.include?(noun) }
      state
    end

    describe 'which ritual check_rituals? performs' do
      it 'performs no ritual while a necromancer spell is being cast' do
        game_answers
        game_state = necro_game_state
        allow(game_state).to receive(:necro_casting?).and_return(true)

        result = build_necro_loot(ritual_type: 'butcher').check_rituals?(game_state)

        expect(perform_commands).to be_empty
        expect(result).to be true
      end

      it 'still performs the ritual with every skill locked when necro_force_rituals is set' do
        %w[Thanatology Skinning First\ Aid].each { |skill| DRSkill._set_xp(skill, 34) }
        game_answers

        build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false, force_rituals: true)
          .check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform dissect on #111'])
      end

      it 'butchers while Thanatology is at 31' do
        DRSkill._set_xp('Thanatology', 31)
        game_answers(butcher: ['Making several deep cuts with your knife'])

        build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: false, butcher_count: 1)
          .check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
      end

      it 'performs no butcher once Thanatology reaches 32' do
        DRSkill._set_xp('Thanatology', 32)
        game_answers

        build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: false, butcher_count: 1)
          .check_rituals?(necro_game_state)

        expect(perform_commands).to be_empty
      end

      it 'still dissects with First Aid locked while Thanatology is below 32' do
        DRSkill._set_xp('First Aid', 34)
        DRSkill._set_xp('Thanatology', 31)
        game_answers

        build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false).check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform dissect on #111'])
      end

      it 'performs no dissect with First Aid locked and Thanatology at 32' do
        DRSkill._set_xp('First Aid', 34)
        DRSkill._set_xp('Thanatology', 32)
        game_answers

        build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false).check_rituals?(necro_game_state)

        expect(perform_commands).to be_empty
      end

      context 'with ritual_type cycle' do
        it 'harvests when Skinning is behind First Aid' do
          DRSkill._set_xp('Skinning', 10)
          DRSkill._set_xp('First Aid', 20)
          game_answers

          build_necro_loot(ritual_type: 'cycle', cycle_rituals: true, dissect_and_butcher: false)
            .check_rituals?(necro_game_state)

          expect(perform_commands).to eq(['perform preserve on #111', 'perform harvest on #111'])
        end

        it 'dissects when First Aid is behind Skinning' do
          DRSkill._set_xp('Skinning', 20)
          DRSkill._set_xp('First Aid', 10)
          game_answers

          build_necro_loot(ritual_type: 'cycle', cycle_rituals: true, dissect_and_butcher: false)
            .check_rituals?(necro_game_state)

          expect(perform_commands).to eq(['perform dissect on #111'])
        end

        it 'still butchers with every skill locked when dissect_and_butcher is set' do
          %w[Thanatology Skinning First\ Aid].each { |skill| DRSkill._set_xp(skill, 34) }
          game_answers(butcher: ['Making several deep cuts with your knife'])

          build_necro_loot(ritual_type: 'cycle', cycle_rituals: true, dissect_and_butcher: true, butcher_count: 1)
            .check_rituals?(necro_game_state)

          expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'perform dissect on #111'])
        end

        it 'still dissects with every skill locked when dissect_and_butcher is off' do
          %w[Thanatology Skinning First\ Aid].each { |skill| DRSkill._set_xp(skill, 34) }
          game_answers

          build_necro_loot(ritual_type: 'cycle', cycle_rituals: true, dissect_and_butcher: false)
            .check_rituals?(necro_game_state)

          expect(perform_commands).to eq(['perform dissect on #111'])
        end

        it 'dissects when Skinning and First Aid are level' do
          DRSkill._set_xp('Skinning', 20)
          DRSkill._set_xp('First Aid', 20)
          game_answers

          build_necro_loot(ritual_type: 'cycle', cycle_rituals: true, dissect_and_butcher: false)
            .check_rituals?(necro_game_state)

          expect(perform_commands).to eq(['perform dissect on #111'])
        end
      end

      it 'asks for no health check on a corpse the game state knows is a construct' do
        allow(DRCH).to receive(:check_health).and_return('wounds' => {})
        game_answers
        game_state = necro_game_state(construct: true)
        allow(game_state).to receive(:wounds=)
        allow(game_state).to receive(:wounds).and_return({})

        build_necro_loot(necro_heal: true, wound_level_threshold: 1).check_rituals?(game_state)

        expect(DRCH).not_to have_received(:check_health)
      end

      it 'tries no further ritual on a corpse once its preserve said it is a construct' do
        game_answers(replies: { 'perform preserve on #111' => 'Rituals do not work upon constructs.' })
        game_state = construct_learning_game_state

        build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false, make_zombie: true)
          .check_rituals?(game_state)

        expect(game_state).to have_received(:construct).with('rat')
        expect(perform_commands).not_to include('perform dissect on #111')
      end

      context 'with a zombie or bone bug to raise' do
        # Every ritual skill locked, so only the healing and pet rituals run.
        before(:each) { %w[Thanatology Skinning First\ Aid].each { |skill| DRSkill._set_xp(skill, 34) } }

        def wounded_game_state
          game_state = necro_game_state
          wounds = nil
          allow(game_state).to receive(:wounds=) { |value| wounds = value }
          allow(game_state).to receive(:wounds) { wounds }
          allow(DRCH).to receive(:check_health).and_return('wounds' => { 3 => ['left arm'] })
          game_state
        end

        it 'heals first and then raises the zombie when necro_corpse_priority is unset' do
          game_answers

          build_necro_loot(ritual_type: 'dissect', necro_corpse_priority: nil, necro_heal: true,
                           wound_level_threshold: 1, make_zombie: true)
            .check_rituals?(wounded_game_state)

          expect(perform_commands).to eq(['perform preserve on #111', 'perform consume on #111',
                                          'perform preserve on #111', 'perform arise on #111'])
        end

        it 'raises the zombie first and then heals when necro_corpse_priority is pet' do
          game_answers

          build_necro_loot(ritual_type: 'dissect', necro_corpse_priority: 'pet', necro_heal: true,
                           wound_level_threshold: 1, make_zombie: true)
            .check_rituals?(wounded_game_state)

          expect(perform_commands).to eq(['perform preserve on #111', 'perform arise on #111',
                                          'perform preserve on #111', 'perform consume on #111'])
        end

        it 'performs no consume while Devour is active' do
          DRSpells._set_active_spells('Devour' => 300)
          game_answers

          build_necro_loot(ritual_type: 'dissect', necro_heal: true, wound_level_threshold: 1)
            .check_rituals?(wounded_game_state)

          expect(perform_commands).to be_empty
        end

        it 'raises no zombie while Call from Beyond is already active' do
          game_answers
          game_state = necro_game_state
          allow(game_state).to receive(:cfb_active?).and_return(true)

          build_necro_loot(ritual_type: 'dissect', make_zombie: true).check_rituals?(game_state)

          expect(perform_commands).to be_empty
        end

        it 'asks for the zombie spells once the arise lands' do
          game_answers
          game_state = necro_game_state

          build_necro_loot(ritual_type: 'dissect', make_zombie: true).check_rituals?(game_state)

          expect(game_state).to have_received(:prepare_nr=).with(true)
          expect(game_state).to have_received(:prepare_cfb=).with(true)
          expect(game_state).not_to have_received(:prepare_cfw=)
        end

        it 'asks for the bone bug spell once the arise lands' do
          game_answers
          game_state = necro_game_state

          build_necro_loot(ritual_type: 'dissect', make_bonebug: true).check_rituals?(game_state)

          expect(game_state).to have_received(:prepare_cfw=).with(true)
          expect(game_state).not_to have_received(:prepare_nr=)
        end
      end
    end

    # dispose_body skins and dissects the corpse only when check_rituals?
    # returns true: a corpse a ritual dissected, harvested or consumed is
    # spent.
    describe 'what check_rituals? returns after the ritual' do
      it 'returns false after a dissect ritual' do
        game_answers

        result = build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: false).check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform dissect on #111'])
        expect(result).to be false
      end

      it 'returns false after a butcher that ends in the dissect' do
        game_answers(butcher: ['Making several deep cuts with your knife'])

        result = build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: true, butcher_count: 1)
                 .check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'perform dissect on #111'])
        expect(result).to be false
      end

      it 'returns true after a butcher with no dissect' do
        game_answers(butcher: ['Making several deep cuts with your knife'])

        result = build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: false, butcher_count: 1)
                 .check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
        expect(result).to be true
      end

      it 'returns false after a harvest, and drops the material when it is not stored' do
        game_answers

        result = build_necro_loot(ritual_type: 'dissect', current_harvest_count: 0, necro_count: 1, necro_store: false)
                 .check_rituals?(necro_game_state)

        expect(sent_commands).to eq(['perform preserve on #111', 'perform harvest on #111', 'drop material'])
        expect(result).to be false
      end

      it 'performs nothing more on a later check once a butcher landed, even when the preserve got no reply' do
        game_answers(replies: { 'perform preserve on #111' => nil }, butcher: ['Making several deep cuts with your knife'])
        loot = build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: false, butcher_count: 1)

        loot.check_rituals?(necro_game_state)
        loot.check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
      end
    end

    describe '#butcher_corpse loop exits' do
      let(:butcher_line) { 'Making several deep cuts with your knife' }

      it 'butchers until the corpse is too battered, then dissects it' do
        game_answers(butcher: [butcher_line, butcher_line, 'much too battered and beat up to extract any body parts from'])

        build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'perform butcher on #111',
                                        'perform butcher on #111', 'perform dissect on #111'])
      end

      it "stops butchering on 'renders it useless for butchering' and still dissects" do
        game_answers(butcher: ['renders it useless for butchering'])

        build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'perform dissect on #111'])
      end

      ['You realize the unfortunate butchery ruins the body for any further attempts at rituals',
       'A failed or completed ritual has rendered this corpse unusable for your purpose',
       'prevents a meaningful dissection'].each do |line|
        it "stops butchering and skips the dissect on '#{line}'" do
          game_answers(butcher: [line])

          build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

          expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
        end
      end

      it 'stops butchering and skips the dissect on a ritual failure' do
        game_answers(butcher: ['You do not have the knowledge required to perform this ritual'])

        build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
      end

      it 'stops butchering, skips the dissect and drops nothing when the butcher gets no reply' do
        allow(DRC).to receive(:right_hand).and_return('heart')
        game_answers(butcher: [])

        build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(sent_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
      end

      it 'records the noun and skips the dissect when the game says the corpse is a construct' do
        game_answers(butcher: ['Rituals do not work upon constructs.'])
        game_state = necro_game_state

        build_necro_loot(butcher_count: nil).butcher_corpse(selected_corpse, 'butcher', game_state)

        expect(game_state).to have_received(:construct).with('rat')
        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111'])
      end

      it 'drops what the butcher left in the right hand after each butcher' do
        allow(DRC).to receive(:right_hand).and_return('heart')
        game_answers(butcher: [butcher_line, butcher_line])

        build_necro_loot(butcher_count: 2).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(sent_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'drop my heart',
                                     'perform butcher on #111', 'drop my heart', 'perform dissect on #111'])
      end

      it 'drops nothing when the right hand is empty after the butcher' do
        game_answers(butcher: [butcher_line])

        build_necro_loot(butcher_count: 1).butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(sent_commands.grep(/\Adrop/)).to be_empty
      end

      it 'butchers butcher_count times when ritual_type is dissect and dissect_and_butcher is set' do
        game_answers(butcher: [butcher_line, butcher_line, butcher_line])

        build_necro_loot(ritual_type: 'dissect', dissect_and_butcher: true, butcher_count: 2)
          .check_rituals?(necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111',
                                        'perform butcher on #111', 'perform dissect on #111'])
      end

      it 'butchers once with butcher_count 1' do
        game_answers(butcher: [butcher_line, butcher_line])

        build_necro_loot(ritual_type: 'butcher', dissect_and_butcher: true, butcher_count: 1)
          .butcher_corpse(selected_corpse, 'butcher', necro_game_state)

        expect(perform_commands).to eq(['perform preserve on #111', 'perform butcher on #111', 'perform dissect on #111'])
      end

      context 'with the weapon in hand' do
        def recording_equipment
          equipment = double('EquipmentManager')
          allow(equipment).to receive(:stow_weapon) { |name| sent_commands << "(stow #{name})" }
          allow(equipment).to receive(:wield_weapon?) { |name, skill| sent_commands << "(wield #{name} for #{skill})" }
          equipment
        end

        it 'puts the weapon away before the preserve and wields it again after the dissect' do
          game_answers(butcher: [butcher_line])

          build_necro_loot(butcher_count: 1, equipment_manager: recording_equipment)
            .butcher_corpse(selected_corpse, 'butcher', necro_game_state)

          expect(sent_commands).to eq(['(stow javelin)', 'perform preserve on #111', 'perform butcher on #111',
                                       'perform dissect on #111', '(wield javelin for Polearms)'])
        end

        it 'wields the weapon again when the butcher loop ends without the dissect' do
          game_answers(butcher: ['You do not have the knowledge required to perform this ritual'])

          build_necro_loot(butcher_count: nil, equipment_manager: recording_equipment)
            .butcher_corpse(selected_corpse, 'butcher', necro_game_state)

          expect(sent_commands).to eq(['(stow javelin)', 'perform preserve on #111', 'perform butcher on #111',
                                       '(wield javelin for Polearms)'])
        end
      end
    end

    describe '#necro_harvest_check with a material count' do
      let(:flawless_glance) { 'You glance down to see some flawless material in your right hand and nothing in your left hand.' }

      it 'drops good material once the container holds harvest_count pieces' do
        game_answers(replies: { 'glance' => flawless_glance, 'put material in my satchel' => 'You put your material in your satchel.' })
        loot = build_necro_loot(necro_store: true, necro_container: 'satchel', necro_count: 3, current_harvest_count: 3)

        loot.necro_harvest_check

        expect(sent_commands).to eq(['glance', 'drop material'])
        expect(loot.instance_variable_get(:@current_harvest_count)).to eq(3)
      end

      it 'stores good material while the container holds one piece fewer than harvest_count' do
        game_answers(replies: { 'glance' => flawless_glance, 'put material in my satchel' => 'You put your material in your satchel.' })
        loot = build_necro_loot(necro_store: true, necro_container: 'satchel', necro_count: 3, current_harvest_count: 2)

        loot.necro_harvest_check

        expect(sent_commands).to eq(['glance', 'put material in my satchel'])
        expect(loot.instance_variable_get(:@current_harvest_count)).to eq(3)
      end
    end
  end
end

# ===================================================================
# LootProcess -- dead-body targeting by creature id (non-necro path)
#
# `dissect` and last-rites `pray` used to interpolate the bare noun from
# DRRoom.dead_npcs, which can bind to a LIVE same-noun mob that wandered
# in between the kill and the dissect (dissect then fails on the living
# creature). They now address the specific dead body by its stable
# <crtrStatus> id, selected from Creature.in_room(:dead).
# ===================================================================
RSpec.describe LootProcess do
  before(:each) do
    ct_setup
    allow(DRC).to receive(:message)
  end

  let(:corpse) { Lich::DragonRealms::CreatureInstance.new(111, 'rat', 'a giant rat', dead: true) }

  def dissect_game_state
    state = instance_double(GameState)
    allow(state).to receive(:dissectable?).and_return(true)
    allow(state).to receive(:construct)
    allow(state).to receive(:undissectable)
    state
  end

  def build_dissect_loot(**overrides)
    lp = LootProcess.allocate
    defaults = { dissect: true, skin: false, dissect_for_thanatology: false, dissect_cycle_skills: [], dissected_corpse_ids: [] }
    defaults.merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
    lp
  end

  describe '#dissected?' do
    before(:each) { allow(DRSkill).to receive(:getxp).and_return(0) }

    it 'addresses the corpse by id, never by noun' do
      allow(DRC).to receive(:bput).and_return('You succeed in dissecting the corpse')
      build_dissect_loot.send(:dissected?, corpse, dissect_game_state)
      expect(DRC).to have_received(:bput).with('dissect #111', any_args)
      expect(DRC).not_to have_received(:bput).with('dissect rat', any_args)
    end

    # A bare `dissect` acts on whichever corpse the game picks, not the one
    # chosen by id, so without a corpse nothing is sent.
    it 'sends no dissect and returns false without a corpse' do
      allow(DRC).to receive(:bput).and_return('You succeed in dissecting the corpse')
      lp = build_dissect_loot

      result = lp.send(:dissected?, nil, dissect_game_state)

      expect(DRC).not_to have_received(:bput)
      expect(result).to be false
      expect(lp.instance_variable_get(:@dissected_corpse_ids)).to be_empty
    end

    # The game refuses this corpse. Retrying with a bare `dissect` would hit
    # whatever corpse the game picks, and while the game kept refusing, the
    # retry called itself again with no bound (one log showed 12 sends in 3 s).
    context 'when the game refuses to let the corpse be dissected' do
      let(:sent) { [] }

      # Answer every dissect with the same refusal, as the game does, and stop
      # the example if the method keeps sending.
      def refuse_every_dissect_with(line)
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          raise "still sending after #{sent.size} dissects" if sent.size >= 25

          line
        end
      end

      {
        'should be left alone'  => 'Perhaps the juvenile wyvern should be left alone.',
        'would probably object' => 'would probably object'
      }.each do |phrase, line|
        it "sends one dissect by id and no bare dissect on '#{phrase}'" do
          refuse_every_dissect_with(line)

          build_dissect_loot.send(:dissected?, corpse, dissect_game_state)

          expect(sent).to eq(['dissect #111'])
        end

        it "returns false and does not record the corpse on '#{phrase}'" do
          refuse_every_dissect_with(line)
          lp = build_dissect_loot

          result = lp.send(:dissected?, corpse, dissect_game_state)

          expect(result).to be false
          expect(lp.instance_variable_get(:@dissected_corpse_ids)).to be_empty
        end

        it "keeps the noun dissectable and dissection on after '#{phrase}'" do
          refuse_every_dissect_with(line)
          gs = dissect_game_state
          lp = build_dissect_loot

          lp.send(:dissected?, corpse, gs)

          expect(gs).not_to have_received(:undissectable)
          expect(gs).not_to have_received(:construct)
          expect(lp.instance_variable_get(:@dissect)).to be true
        end
      end

      it 'dissects the next corpse by its own id after a refusal' do
        replies = ['Perhaps the juvenile wyvern should be left alone.', 'You succeed in dissecting the corpse']
        allow(DRC).to receive(:bput) do |command, *_patterns|
          sent << command
          replies.shift
        end
        next_corpse = Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true)
        lp = build_dissect_loot

        lp.send(:dissected?, corpse, dissect_game_state)
        result = lp.send(:dissected?, next_corpse, dissect_game_state)

        expect(sent).to eq(['dissect #111', 'dissect #222'])
        expect(result).to be true
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to eq([222])
      end
    end

    it 'marks a construct by noun when rituals do not work on it' do
      allow(DRC).to receive(:bput).and_return('Rituals do not work upon constructs')
      gs = dissect_game_state
      expect(gs).to receive(:construct).with('rat')
      expect(gs).to receive(:undissectable).with('rat')
      build_dissect_loot.send(:dissected?, corpse, gs)
    end

    # name-less crtrStatus window: id present, noun not yet. We still dissect by
    # id, and never pollute the species memory with a nil noun.
    it 'does not construct-mark a nil-noun corpse' do
      allow(DRC).to receive(:bput).and_return('Rituals do not work upon constructs')
      nameless = Lich::DragonRealms::CreatureInstance.new(55, nil, nil, dead: true)
      gs = dissect_game_state
      build_dissect_loot.send(:dissected?, nameless, gs)
      expect(DRC).to have_received(:bput).with('dissect #55', any_args)
      expect(gs).not_to have_received(:construct)
      expect(gs).not_to have_received(:undissectable)
    end

    # A dissected corpse lingers dead in the roster until decay; track the id so
    # we don't re-fire dissect at it every pass.
    it 'records the corpse id on a successful dissect' do
      allow(DRC).to receive(:bput).and_return('You succeed in dissecting the corpse')
      lp = build_dissect_loot
      lp.send(:dissected?, corpse, dissect_game_state)
      expect(lp.instance_variable_get(:@dissected_corpse_ids)).to include(111)
    end

    it 'reports dissected without re-firing for an already-dissected corpse' do
      allow(DRC).to receive(:bput)
      lp = build_dissect_loot(dissected_corpse_ids: [corpse.id])
      expect(lp.send(:dissected?, corpse, dissect_game_state)).to be true
      expect(DRC).not_to have_received(:bput).with(/\Adissect/, any_args)
    end

    # A fumble does not always ruin the corpse: a second try on the same body a
    # few seconds later can still succeed. skinning.dissect_retry_once decides
    # whether combat-trainer tries once more; when it does, it addresses the
    # same corpse by id and reads the reply, and only while that corpse is
    # still lying dead in the room.
    context 'when the dissect is fumbled ("no insights")' do
      let(:fumble) { "With all the grace of a crocodile in dancer's shoes, you utterly fumble the attempt.  You'll gain no insights from this attempt." }
      let(:success) { "You smoothly open the corpse of the giant rat, revealing several interesting anatomical structures and features.  Your understanding of the giant rat's bodily structure is reinforced.  You succeed in dissecting the corpse." }
      let(:dissects) { [] }
      let(:fputs) { [] }

      # Answer each dissect with the next reply in order, recording the command
      # and the reply patterns it was sent with.
      def answer_dissects(*replies)
        allow(DRC).to receive(:bput) do |command, *patterns|
          dissects << [command, patterns]
          replies.shift
        end
      end

      def fumble_loot(**overrides)
        lp = build_dissect_loot(**overrides)
        allow(lp).to receive(:waitrt?)
        allow(lp).to receive(:fput) { |command| fputs << command }
        lp
      end

      it 'does not dissect again when dissect_retry_once is off' do
        Lich::DragonRealms::Creature._set_room([corpse])
        answer_dissects(fumble, success)
        lp = fumble_loot(dissect_retry_once: false)

        result = lp.send(:dissected?, corpse, dissect_game_state)

        expect(dissects.map(&:first)).to eq(['dissect #111'])
        expect(fputs).to be_empty
        expect(result).to be false
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to be_empty
      end

      it 'tries the same corpse once more by id, reads the reply and records the success when dissect_retry_once is on' do
        Lich::DragonRealms::Creature._set_room([corpse])
        answer_dissects(fumble, success)
        lp = fumble_loot(dissect_retry_once: true)

        result = lp.send(:dissected?, corpse, dissect_game_state)

        expect(dissects.map(&:first)).to eq(['dissect #111', 'dissect #111'])
        expect(dissects.last.last).to include(/^[^"]*?You succeed in dissecting the corpse/)
        expect(fputs).to be_empty
        expect(lp).to have_received(:waitrt?).once
        expect(result).to be true
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to eq([111])
      end

      it 'tries only once more when the retry is fumbled too' do
        Lich::DragonRealms::Creature._set_room([corpse])
        answer_dissects(fumble, fumble, success)
        lp = fumble_loot(dissect_retry_once: true)

        result = lp.send(:dissected?, corpse, dissect_game_state)

        expect(dissects.map(&:first)).to eq(['dissect #111', 'dissect #111'])
        expect(fputs).to be_empty
        expect(result).to be false
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to be_empty
      end

      it 'does not retry once the corpse is no longer lying dead in the room' do
        Lich::DragonRealms::Creature._set_room([])
        answer_dissects(fumble, success)
        lp = fumble_loot(dissect_retry_once: true)

        result = lp.send(:dissected?, corpse, dissect_game_state)

        expect(dissects.map(&:first)).to eq(['dissect #111'])
        expect(fputs).to be_empty
        expect(result).to be false
      end

      it 'sends nothing at all without a corpse, even with dissect_retry_once on' do
        Lich::DragonRealms::Creature._set_room([corpse])
        answer_dissects(fumble, success)
        lp = fumble_loot(dissect_retry_once: true)

        result = lp.send(:dissected?, nil, dissect_game_state)

        expect(dissects).to be_empty
        expect(fputs).to be_empty
        expect(result).to be false
      end
    end
  end

  # Corpse handling only acts on the game's own lines. Other players' speech,
  # whispers and ESP reach the same Flags matchers and bput reply patterns
  # (bput returns the first line any pattern matches), and must not stop the
  # looting, disable skinning or dissection for the rest of the run, or throw
  # away harvested material.
  describe 'corpse handling ignores other players\' speech and ESP' do
    let(:sent) { [] }

    # Register the script's own Flags.add statement for key, evaluated inside
    # LootProcess the way initialize runs it.
    def register_loot_flag(key)
      require 'prism'
      source = File.read(File.join(__dir__, '..', 'combat-trainer.lic'))
      find = lambda do |node|
        return node if node.is_a?(Prism::CallNode) && node.name == :add && node.receiver&.slice == 'Flags' &&
                       node.arguments&.arguments&.first.is_a?(Prism::StringNode) && node.arguments.arguments.first.unescaped == key

        node.compact_child_nodes.each do |child|
          found = find.call(child)
          return found if found
        end
        nil
      end
      LootProcess.class_eval(find.call(Prism.parse(source).value).slice)
    end

    include GameLineFeed

    # Answer each command with the lines listed for it (by prefix); anything
    # else gets a plain roundtime.
    def replies(map)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        lines = map.find { |prefix, _| command.start_with?(prefix) }&.last
        lines ? game_reply(lines, patterns) : 'Roundtime'
      end
    end

    def player_shapes_xml(text)
      [%(<pushStream id="thoughts"/>[General][Mallory] "#{text}"<popStream/>),
       %(<preset id='speech'>Mallory says</preset>, "#{text}"),
       %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{text}"<popStream/>)]
    end

    def player_shapes(text) = [%([General][Mallory] "#{text}"), %(Mallory says, "#{text}"), %(Mallory whispers, "#{text}")]

    def corpse_game_state
      gs = instance_double(GameState, skinnable?: true, necro_casting?: false, need_bundle: false, blessed_room: false)
      allow(gs).to receive(:dissectable?).and_return(true)
      allow(gs).to receive(:unskinnable)
      allow(gs).to receive(:undissectable)
      allow(gs).to receive(:construct)
      allow(gs).to receive(:need_bundle=)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      gs
    end

    def build_corpse_loot(**overrides)
      lp = LootProcess.allocate
      { skin: true, dissect: true, dissect_for_thanatology: false, arrange_for_dissect: false, arrange_count: 1,
        arrange_all: false, arrange_types: {}, tie_bundle: false, dissect_cycle_skills: ['Skinning', 'First Aid'],
        skinned_corpse_ids: [], dissected_corpse_ids: [], looted_corpse_ids: [], untyped_arrange_nouns: [],
        corpses_in_use: {}, corpses_searched_by_others: {}, corpses_in_use_lock: Mutex.new, loot_bodies: true, loot_timer: Time.now - 100, loot_delay: 0, last_rites: false, last_rites_timer: Time.now,
        custom_loot_type: '', necro_store: true, necro_count: 5, current_harvest_count: 0, necro_container: 'satchel',
        equipment_manager: double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil, is_listed_item?: false) }
        .merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      lp
    end

    before(:each) do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRSkill).to receive(:getxp).and_return(0)
    end

    describe '#arrange_mob' do
      it 'keeps skinning enabled when another player says the corpse cannot be skinned' do
        gs = corpse_game_state
        lp = build_corpse_loot
        player_shapes('that one cannot be skinned').each do |line|
          replies('arrange' => [line, 'You complete arranging the giant rat.'])
          lp.send(:arrange_mob, 'rat', gs, corpse)
        end
        expect(gs).not_to have_received(:unskinnable)
        expect(lp.instance_variable_get(:@skin)).to be true
      end

      it 'still marks the creature unskinnable on the game\'s cannot-be-skinned reply' do
        gs = corpse_game_state
        lp = build_corpse_loot
        replies('arrange' => ['The giant rat cannot be skinned.'])
        lp.send(:arrange_mob, 'rat', gs, corpse)
        expect(gs).to have_received(:unskinnable).with('rat')
        expect(lp.instance_variable_get(:@skin)).to be true
      end

      it 'still records the corpse on the game\'s already-skinned reply' do
        lp = build_corpse_loot
        replies('arrange' => ['The giant rat has already been skinned.'])
        lp.send(:arrange_mob, 'rat', corpse_game_state, corpse)
        expect(lp.instance_variable_get(:@skinned_corpse_ids)).to eq([111])
      end
    end

    describe '#check_skinning' do
      it 'keeps the creature skinnable when another player says it cannot be skinned' do
        gs = corpse_game_state
        lp = build_corpse_loot
        player_shapes('it cannot be skinned').each do |line|
          lp.instance_variable_set(:@skinned_corpse_ids, [])
          replies('skin' => [line, 'Roundtime: 3 sec.'])
          lp.send(:check_skinning, 'rat', gs, corpse)
        end
        expect(gs).not_to have_received(:unskinnable)
        expect(lp.instance_variable_get(:@skinned_corpse_ids)).to eq([111])
      end

      it 'keeps skinning enabled when another player says a better weapon is needed' do
        lp = build_corpse_loot
        replies('skin' => [player_shapes('you need a more appropriate weapon').first, 'Roundtime: 3 sec.'])
        lp.send(:check_skinning, 'rat', corpse_game_state, corpse)
        expect(lp.instance_variable_get(:@skin)).to be true
      end

      it 'still marks the creature unskinnable on the game\'s reply' do
        gs = corpse_game_state
        replies('skin' => ['The giant rat cannot be skinned.'])
        build_corpse_loot.send(:check_skinning, 'rat', gs, corpse)
        expect(gs).to have_received(:unskinnable).with('rat')
      end

      it 'keeps needing a bundle when another player claims to tap a tight one' do
        gs = corpse_game_state
        allow(gs).to receive(:need_bundle).and_return(true)
        replies('tap my bundle' => [player_shapes('You tap a tight bundle inside my pack').last, 'I could not find what you were referring to.'],
                'skin'          => ['Roundtime: 3 sec.'])
        build_corpse_loot.send(:check_skinning, 'rat', gs, corpse)
        expect(gs).not_to have_received(:need_bundle=)
      end

      it 'stops needing a bundle on the game\'s tight-bundle reply' do
        gs = corpse_game_state
        allow(gs).to receive(:need_bundle).and_return(true)
        replies('tap my bundle' => ['You tap a tight bundle that you are wearing.'], 'skin' => ['Roundtime: 3 sec.'])
        build_corpse_loot.send(:check_skinning, 'rat', gs, corpse)
        expect(gs).to have_received(:need_bundle=).with(false)
      end
    end

    describe '#dissected?' do
      let(:success) { "You smoothly open the corpse of the giant rat, revealing several interesting anatomical structures and features.  Your understanding of the giant rat's bodily structure is reinforced.  You succeed in dissecting the corpse." }

      it 'keeps dissecting enabled when another player says it is a waste of time' do
        gs = corpse_game_state
        lp = build_corpse_loot
        ["That'd be a waste of time.", 'While likely a fascinating study', 'You do not yet possess the knowledge'].each do |text|
          player_shapes(text).each do |line|
            lp.instance_variable_set(:@dissected_corpse_ids, [])
            replies('dissect' => [line, success])
            expect(lp.send(:dissected?, corpse, gs)).to be true
          end
        end
        expect(gs).not_to have_received(:undissectable)
        expect(lp.instance_variable_get(:@dissect)).to be true
      end

      it 'does not mark a construct when another player names one' do
        gs = corpse_game_state
        replies('dissect' => [player_shapes('Rituals do not work upon constructs').first, success])
        build_corpse_loot.send(:dissected?, corpse, gs)
        expect(gs).not_to have_received(:construct)
      end

      it 'still records the game\'s success line, which carries text before the phrase' do
        lp = build_corpse_loot
        replies('dissect' => [success])
        expect(lp.send(:dissected?, corpse, corpse_game_state)).to be true
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to eq([111])
      end

      it 'still marks the creature undissectable on the game\'s waste-of-time reply' do
        gs = corpse_game_state
        lp = build_corpse_loot
        replies('dissect' => ["That'd be a waste of time."])
        lp.send(:dissected?, corpse, gs)
        expect(gs).to have_received(:undissectable).with('rat')
        expect(lp.instance_variable_get(:@dissect)).to be true
      end
    end

    describe '#necro_harvest_check' do
      let(:glance) { 'You glance down to see some flawless material in your right hand and nothing in your left hand.' }

      it 'keeps high-quality material when another player speaks a glance line' do
        player_shapes('You glance down at your feet').each do |line|
          replies('glance' => [line, glance], 'put material' => ['You put your material in your satchel.'])
          build_corpse_loot.send(:necro_harvest_check)
        end
        expect(sent).not_to include('drop material')
      end

      it 'stores the material when another player says it does not fit' do
        lp = build_corpse_loot
        replies('glance' => [glance], 'put material' => [player_shapes("material doesn't seem to fit").first, 'You put your material in your satchel.'])
        lp.send(:necro_harvest_check)
        expect(sent).not_to include('drop material')
        expect(lp.instance_variable_get(:@current_harvest_count)).to eq(1)
      end

      it 'still drops the material on the game\'s does-not-fit reply' do
        replies('glance' => [glance], 'put material' => ["The material doesn't seem to fit in your satchel."])
        build_corpse_loot.send(:necro_harvest_check)
        expect(sent).to include('drop material')
      end
    end
  end

  # A creature that cannot be skinned or dissected says so by name, and the
  # script already remembers that noun. Mixed hunts (an undead or construct
  # next to ordinary creatures) must go on skinning and dissecting the others.
  # Only a reply about the character, not the creature, turns the activity off
  # for the rest of the run.
  describe 'skinning and dissection are turned off per creature, not per run' do
    include GameLineFeed

    let(:sent) { [] }
    let(:moradu) { Lich::DragonRealms::CreatureInstance.new(111, 'moradu', 'a moradu', dead: true) }
    let(:gargoyle) { Lich::DragonRealms::CreatureInstance.new(112, 'gargoyle', 'a marble gargoyle', dead: true) }
    let(:zombie) { Lich::DragonRealms::CreatureInstance.new(113, 'goblin', 'a zombie goblin', dead: true) }
    let(:rat) { Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true) }
    let(:skinned_rat) { 'You skin the giant rat, getting a fair quality rat pelt.  Roundtime: 3 sec.' }
    let(:dissected_rat) { "You smoothly open the corpse of the giant rat, revealing several interesting anatomical structures and features.  Your understanding of the giant rat's bodily structure is reinforced.  You succeed in dissecting the corpse." }

    # The real GameState noun memory, nothing else.
    def noun_memory
      gs = GameState.allocate
      { no_skins: [], no_dissect: [], constructs: [], need_bundle: false }
        .each { |k, v| gs.instance_variable_set(:"@#{k}", v) }
      gs
    end

    def corpse_loot(**overrides)
      lp = LootProcess.allocate
      { skin: true, dissect: false, dissect_for_thanatology: false, dissect_priority: [], arrange_for_dissect: false,
        arrange_count: 1, arrange_all: false, arrange_types: {}, tie_bundle: false, dissect_cycle_skills: ['Skinning'],
        skinned_corpse_ids: [], dissected_corpse_ids: [], untyped_arrange_nouns: [],
        equipment_manager: double('EquipmentManager', stow_weapon: nil, is_listed_item?: false) }
        .merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      lp
    end

    # Answer each command (by its first word and corpse id) with one game line;
    # DRC.bput returns the matched text of the first pattern that matches it.
    def game_replies(map)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        line = map.find { |prefix, _| command.start_with?(prefix) }&.last || 'Roundtime: 1 sec.'
        game_reply([line], patterns)
      end
    end

    before(:each) do
      Lich::DragonRealms::Creature._set_room([moradu, gargoyle, zombie, rat])
      allow(DRSkill).to receive(:getxp).and_return(0)
      allow(DRSkill).to receive(:getrank).and_return(0)
    end

    it 'goes on skinning other creatures after the arrange reply names one that cannot be skinned' do
      gs = noun_memory
      lp = corpse_loot
      game_replies('arrange #111' => "The moradu cannot be skinned, so you can't arrange it either.",
                   'arrange #222' => 'You complete arranging the giant rat.',
                   'skin #222'    => skinned_rat)
      lp.send(:skin_or_dissect, moradu, gs)
      lp.send(:skin_or_dissect, rat, gs)

      expect(gs.skinnable?('moradu')).to be false
      expect(gs.skinnable?('rat')).to be true
      expect(lp.instance_variable_get(:@skin)).to be true
      expect(lp.instance_variable_get(:@dissect_cycle_skills)).to eq(['Skinning'])
      expect(sent).to eq(['arrange #111 for skin', 'arrange #222 for skin', 'skin #222'])
    end

    it 'keeps skinning in the dissection cycle after one creature cannot be skinned' do
      gs = noun_memory
      lp = corpse_loot(dissect: true, dissect_cycle_skills: ['First Aid', 'Skinning'])
      allow(DRSkill).to receive(:getxp) { |skill| skill == 'First Aid' ? 10 : 0 }
      game_replies('arrange #111' => 'The moradu cannot be skinned.',
                   'arrange #222' => 'You complete arranging the giant rat.',
                   'skin #222'    => skinned_rat)
      lp.send(:skin_or_dissect, moradu, gs)
      lp.send(:skin_or_dissect, rat, gs)

      expect(lp.instance_variable_get(:@dissect_cycle_skills)).to eq(['First Aid', 'Skinning'])
      expect(sent.last).to eq('skin #222')
    end

    it 'goes on dissecting other creatures after one is a construct' do
      gs = noun_memory
      lp = corpse_loot(skin: false, dissect: true, dissect_cycle_skills: ['First Aid'])
      game_replies('dissect #112' => 'While likely a fascinating study, the marble gargoyle would not be useful to your understanding of First Aid.',
                   'dissect #222' => dissected_rat)
      lp.send(:skin_or_dissect, gargoyle, gs)
      lp.send(:skin_or_dissect, rat, gs)

      expect(gs.dissectable?('gargoyle')).to be false
      expect(lp.instance_variable_get(:@dissect)).to be true
      expect(lp.instance_variable_get(:@dissect_cycle_skills)).to eq(['First Aid'])
      expect(sent).to eq(['dissect #112', 'dissect #222'])
    end

    it 'goes on dissecting other creatures after one is undead' do
      gs = noun_memory
      lp = corpse_loot(skin: false, dissect: true, dissect_for_thanatology: true, dissect_cycle_skills: ['Thanatology', 'First Aid'])
      game_replies('dissect #113' => "That'd be a waste of time. The rotted remains of the unliving are a poor study of how a body functions when alive.",
                   'dissect #222' => dissected_rat)
      lp.send(:skin_or_dissect, zombie, gs)
      lp.send(:skin_or_dissect, rat, gs)

      expect(gs.dissectable?('goblin')).to be false
      expect(lp.instance_variable_get(:@dissect)).to be true
      expect(lp.instance_variable_get(:@dissect_cycle_skills)).to eq(['Thanatology', 'First Aid'])
      expect(sent).to eq(['dissect #113', 'dissect #222'])
    end

    it 'skins an undead creature it cannot dissect' do
      gs = noun_memory
      lp = corpse_loot(dissect: true, dissect_cycle_skills: ['First Aid', 'Skinning'])
      allow(DRSkill).to receive(:getxp) { |skill| skill == 'Skinning' ? 10 : 0 }
      game_replies('dissect #113' => "That'd be a waste of time. The rotted remains of the unliving are a poor study of how a body functions when alive.",
                   'arrange #113' => 'You complete arranging the zombie goblin.',
                   'skin #113'    => 'You skin the zombie goblin.  Roundtime: 3 sec.')
      lp.send(:skin_or_dissect, zombie, gs)

      expect(sent).to eq(['dissect #113', 'arrange #113 for skin', 'skin #113'])
    end

    # Below Circle 10 the game refuses every dissection, whatever the creature,
    # so this one reply still ends dissection for the run.
    it 'stops dissecting for the run when the character is not yet able to dissect' do
      gs = noun_memory
      lp = corpse_loot(skin: false, dissect: true, dissect_cycle_skills: ['First Aid'])
      game_replies('dissect' => 'You do not yet possess the knowledge required to perform this task.')
      lp.send(:skin_or_dissect, moradu, gs)
      lp.send(:skin_or_dissect, rat, gs)

      expect(lp.instance_variable_get(:@dissect)).to be false
      expect(lp.instance_variable_get(:@dissect_cycle_skills)).to eq([])
      expect(sent).to eq(['dissect #111'])
    end
  end

  # Two dissect replies say the corpse is finished with, and both were seen
  # in the field. "You'll learn nothing further of value from the ... mutilated
  # remains" comes after the corpse has already been skinned or dissected (seen
  # after another player skinned it); a skin then only gets "has already been
  # skinned". "What
  # exactly are you trying to dissect?" comes when the corpse has decayed
  # between the kill and the dissect. Either way the corpse is recorded as done,
  # so it is neither dissected again nor arranged and skinned.
  describe 'dissect replies that say the corpse is finished with' do
    include GameLineFeed

    let(:sent) { [] }
    let(:blademaster) { Lich::DragonRealms::CreatureInstance.new(37_080_371, 'blademaster', "elder Adan'f blademaster", dead: true) }
    let(:moth) { Lich::DragonRealms::CreatureInstance.new(37_586_953, 'moth', 'void-black umbral moth', dead: true) }
    let(:learn_nothing) { "You'll learn nothing further of value from the Adan'f blademaster's mutilated remains." }
    let(:what_exactly) { 'What exactly are you trying to dissect?' }
    let(:fumble) { "With all the grace of a crocodile in dancer's shoes, you utterly fumble the attempt.  You'll gain no insights from this attempt." }

    def finished_game_state
      gs = instance_double(GameState, skinnable?: true, dissectable?: true, necro_casting?: false, need_bundle: false)
      allow(gs).to receive(:sort_by_rate_then_rank) { |skills, _priority| skills }
      allow(gs).to receive(:undissectable)
      allow(gs).to receive(:unskinnable)
      allow(gs).to receive(:construct)
      gs
    end

    def finished_loot(**overrides)
      lp = LootProcess.allocate
      { skin: true, dissect: true, dissect_for_thanatology: false, dissect_priority: nil, dissect_retry_once: false,
        arrange_for_dissect: false, arrange_count: 1, arrange_all: false, arrange_types: {}, untyped_arrange_nouns: [],
        dissect_cycle_skills: ['First Aid'], skinned_corpse_ids: [], dissected_corpse_ids: [] }
        .merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      allow(lp).to receive(:pause)
      allow(lp).to receive(:waitrt?)
      lp
    end

    # DRC.bput answers each command from the lines listed for the first
    # prefix it starts with, picked as GameLineFeed#game_reply picks them.
    def answer(map)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        game_reply(map.find { |prefix, _| command.start_with?(prefix) }&.last || ['Roundtime: 1 sec.'], patterns)
      end
    end

    before(:each) do
      Lich::DragonRealms::Creature._set_room([blademaster, moth])
      allow(DRSkill).to receive(:getxp).and_return(10)
      allow(DRC).to receive(:left_hand).and_return(nil)
      allow(DRC).to receive(:right_hand).and_return(nil)
    end

    it "sends no arrange or skin after 'learn nothing further' on a skinned corpse" do
      answer('dissect #' => [learn_nothing],
             'arrange #' => ["You make a mistake while arranging the Adan'f blademaster."],
             'skin #'    => ['The blademaster has already been skinned.'])

      finished_loot.send(:skin_or_dissect, blademaster, finished_game_state)

      expect(sent).to eq(['dissect #37080371'])
    end

    it "sends no arrange or skin after 'What exactly' on a corpse that has decayed" do
      answer('dissect #' => [what_exactly], 'arrange #' => ['Arrange what?'], 'skin #' => ['Skin what?'])

      finished_loot.send(:skin_or_dissect, moth, finished_game_state)

      expect(sent).to eq(['dissect #37586953'])
    end

    {
      "'learn nothing further'" => [:blademaster, :learn_nothing],
      "'What exactly'"          => [:moth, :what_exactly]
    }.each do |label, (corpse_name, reply_name)|
      it "records the corpse as done and returns true on #{label}" do
        corpse = public_send(corpse_name)
        answer('dissect #' => [public_send(reply_name)])
        lp = finished_loot

        result = lp.send(:dissected?, corpse, finished_game_state)

        expect(result).to be true
        expect(lp.instance_variable_get(:@dissected_corpse_ids)).to eq([corpse.id])
      end

      it "does not dissect the same corpse again after #{label}" do
        corpse = public_send(corpse_name)
        answer('dissect #' => [public_send(reply_name)])
        lp = finished_loot
        gs = finished_game_state

        lp.send(:dissected?, corpse, gs)
        lp.send(:dissected?, corpse, gs)

        expect(sent).to eq(["dissect ##{corpse.id}"])
      end

      it "keeps the noun dissectable and dissection on after #{label}" do
        corpse = public_send(corpse_name)
        answer('dissect #' => [public_send(reply_name)])
        lp = finished_loot
        gs = finished_game_state

        lp.send(:dissected?, corpse, gs)

        expect(gs).not_to have_received(:undissectable)
        expect(gs).not_to have_received(:construct)
        expect(lp.instance_variable_get(:@dissect)).to be true
      end

      it "says in debug mode that the corpse is done after #{label}" do
        corpse = public_send(corpse_name)
        answer('dissect #' => [public_send(reply_name)])
        lp = finished_loot
        allow(lp).to receive(:echo)
        debug_before = $debug_mode_ct
        $debug_mode_ct = true

        lp.send(:dissected?, corpse, finished_game_state)

        expect(lp).to have_received(:echo).with("corpse-track: mark ##{corpse.id} done (nothing left to dissect)")
      ensure
        $debug_mode_ct = debug_before
      end
    end

    # Another player saying either line must not stand in for the game's reply:
    # the game's own fumble that follows is what counts.
    [
      "You'll learn nothing further of value from the Adan'f blademaster's mutilated remains.",
      'What exactly are you trying to dissect?'
    ].each do |text|
      it "does not record the corpse when another player says '#{text}'" do
        [%([General][Mallory] "#{text}"), %(Mallory says, "#{text}"), %(Mallory whispers, "#{text}")].each do |spoken|
          answer('dissect #' => [spoken, fumble])
          lp = finished_loot

          expect(lp.send(:dissected?, blademaster, finished_game_state)).to be false
          expect(lp.instance_variable_get(:@dissected_corpse_ids)).to be_empty
        end
      end
    end
  end

  def build_dispose_loot(**overrides)
    lp = LootProcess.allocate
    defaults = {
      loot_bodies: true, loot_timer: Time.now - 100, loot_delay: 0,
      last_rites: true, last_rites_timer: Time.now - 700, custom_loot_type: '',
      looted_corpse_ids: [], skinned_corpse_ids: [], dissected_corpse_ids: [],
      corpses_in_use: {}, corpses_searched_by_others: {}, corpses_in_use_lock: Mutex.new
    }
    defaults.merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
    lp
  end

  describe '#dispose_body' do
    it 'prays over the corpse by id for last rites' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You pray fervently')
      gs = instance_double(GameState, blessed_room: true)
      allow(gs).to receive(:mob_died=)
      build_dispose_loot.dispose_body(gs)
      expect(DRC).to have_received(:bput).with('pray #111', any_args)
    end

    # DRRoom says a body is present, but no id is available yet (roster divergence
    # / name-less window). We must NOT fall back to the noun -- that reintroduces
    # the live/dead collision -- so we skip every dead-body action this tick.
    it 'skips pray/dissect when no corpse id is available' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([])
      allow(DRC).to receive(:bput).and_return('Roundtime')
      gs = instance_double(GameState, blessed_room: true, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      build_dispose_loot.dispose_body(gs)
      expect(DRC).not_to have_received(:bput).with(/\Apray /, any_args)
      expect(DRC).not_to have_received(:bput).with(/\Adissect/, any_args)
    end

    # Loot the exact corpse we processed by its id -- a looted corpse vanishes
    # shortly after, so a bare LOOT can bind to the wrong/absent body.
    it 'loots the corpse by its id, keeping the configured loot type' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(custom_loot_type: 'treasure')
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).to have_received(:bput).with('loot #111 treasure', any_args)
    end

    it 'omits the loot-type token when none is configured' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).to have_received(:bput).with('loot #111', any_args)
    end

    it 'records the corpse id after looting it' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to include(111)
    end

    # Group hunt: a teammate searches the corpse first, so loot-by-id gets
    # "The <mob> has already been searched for that!". That must be a matcher, or
    # bput hangs the full 15s mid-combat. Terminal -> loop exits, corpse marked.
    it 'treats "already been searched" as terminal loot and marks the corpse looted' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('already been searched')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).to have_received(:bput).with('loot #111', 'You search', 'I could not find what you were referring to', 'and get ready to search it', 'already been searched')
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to include(111)
    end

    # A looted corpse lingers dead in the roster until decay; don't re-search it.
    it 'does not re-loot a corpse already recorded as looted' do
      DRRoom.dead_npcs = ['rat']
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(looted_corpse_ids: [corpse.id])
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).not_to have_received(:bput).with(/\Aloot/, any_args)
    end

    # Regression: a looted corpse lingers dead in the roster (~6-7s until decay),
    # and the roster is oldest-id-first, so it sits at the head. dispose_body used
    # to act only on the roster's first corpse and skip when it was already
    # looted -- so a stale looted body at the head blocked every newer corpse
    # behind it until it decayed (one loot per decay window). We must skip the
    # looted head and loot the next un-looted corpse the same pass.
    it 'skips a lingering looted corpse and loots the next un-looted one the same pass' do
      fresh = Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true)
      DRRoom.dead_npcs = %w[rat rat]
      Lich::DragonRealms::Creature._set_room([corpse, fresh])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(looted_corpse_ids: [corpse.id])
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).to have_received(:bput).with('loot #222', any_args)
      expect(DRC).not_to have_received(:bput).with('loot #111', any_args)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to include(222)
    end

    # The all-looted no-op must not fall back to a bare LOOT: with every roster
    # corpse already searched, a bare `loot` would re-search a decaying body
    # every tick. (An empty roster sends nothing either -- see 'corpse presence
    # follows the Creature roster'.)
    it 'issues no loot command when every roster corpse is already looted' do
      other = Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true)
      DRRoom.dead_npcs = %w[rat rat]
      Lich::DragonRealms::Creature._set_room([corpse, other])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(looted_corpse_ids: [corpse.id, other.id])
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(DRC).not_to have_received(:bput).with(/\Aloot/, any_args)
    end

    # Regression: the all-looted early return must reset @loot_timer like every
    # other exit that gets past the loot-delay gate, so @loot_delay throttles it.
    # Without the reset, at loot_delay > 0 the prune + selection re-ran every tick
    # while already-looted corpses lingered instead of once per loot_delay.
    it 'resets the loot timer on the all-looted early return so the delay gate throttles it' do
      other = Lich::DragonRealms::CreatureInstance.new(222, 'rat', 'a giant rat', dead: true)
      DRRoom.dead_npcs = %w[rat rat]
      Lich::DragonRealms::Creature._set_room([corpse, other])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(looted_corpse_ids: [corpse.id, other.id], loot_timer: Time.now - 100)
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(lp.instance_variable_get(:@loot_timer)).to be_within(2).of(Time.now)
    end

    # The action trackers must stay bounded to the current room. Every pulse
    # rebuilds the dead roster, so an id we recorded that is no longer present
    # belongs to a decayed corpse and is dropped -- otherwise the lists grow for
    # the whole session. Ids still present are kept so we don't re-act on them.
    it 'prunes tracked corpse ids that are no longer in the dead roster' do
      DRRoom.dead_npcs = ['rat']
      # Only #111 is still present; 999/888/777 are ids of corpses that decayed.
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      lp = build_dispose_loot(
        looted_corpse_ids: [corpse.id, 999],
        skinned_corpse_ids: [corpse.id, 888],
        dissected_corpse_ids: [777]
      )
      allow(lp).to receive(:check_rituals?).and_return(false)
      lp.dispose_body(gs)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to eq([corpse.id])
      expect(lp.instance_variable_get(:@skinned_corpse_ids)).to eq([corpse.id])
      expect(lp.instance_variable_get(:@dissected_corpse_ids)).to eq([])
    end
  end

  # Another player arranging or skinning a corpse keeps us off that corpse
  # only, and only while their lines keep coming. The game names the corpse by
  # its exist id in the raw XML; Flags only see the line with its links
  # removed, so the script reads the id with a DownstreamHook. Real lines:
  # Evro's log 2026-12-11 09:00:00-04 UTC (Qizhan skinning moradu 44308409)
  # and Cithrin's 2026-12-15 14:45:40 UTC (Mahe arranging moth 65031491).
  describe "another player's corpse work" do
    qizhan_knife_line = '<a exist="-10609750" noun="Qizhan">Qizhan</a> kneels down briefly and draws a knife.  ' \
                            '<a exist="-10609750" noun="Qizhan">She</a> proceeds to make a long, thin cut across the ' \
                            '<pushBold/><a exist="44308409" noun="moradu">moradu</a><popBold/>\'s corpse.'

    let(:sent) { [] }

    # A LootProcess built by its own initialize, so whatever it registers to
    # read other players' lines is the real thing.
    def started_loot_process(loot_bodies: true)
      $test_data = OpenStruct.new(spells: OpenStruct.new(rituals: {}), items: OpenStruct.new(gem_nouns: []))
      settings = OpenStruct.new(skinning: {}, thanatology: { 'ritual_type' => 'cycle' }, zombie: {}, bonebug: {}, necromancer_healing: {},
                                loot_bodies: loot_bodies, loot_delay: 0)
      lp = LootProcess.new(settings, double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil, is_listed_item?: false))
      allow(lp).to receive(:waitrt?)
      lp
    end

    # deliver: one raw server line, the way lich-5 hands it on. Flags see it
    # with the links removed; the DownstreamHooks get it as sent, links and all.
    include GameLineFeed

    def moradu(id) = Lich::DragonRealms::CreatureInstance.new(id, 'moradu', 'jeol moradu', dead: true)

    def loot_game_state
      gs = instance_double(GameState, necro_casting?: false, blessed_room: false, skinnable?: false, dissectable?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      gs
    end

    before(:each) do
      @flags_before = Flags.matchers.keys
      @hooks_before = DownstreamHook.list
      allow(DRC).to receive(:bput) { |command, *_| sent << command and 'You search' }
    end

    after(:each) do
      (Flags.matchers.keys - @flags_before).each { |key| Flags.delete(key) }
      (DownstreamHook.list - @hooks_before).each { |name| DownstreamHook.remove(name) }
    end

    it "loots the room's other corpse while Qizhan skins hers" do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409), moradu(44308433)])

      deliver(qizhan_knife_line)
      lp.dispose_body(loot_game_state)

      expect(sent).to eq(['loot #44308433'])
    end

    it "loots Qizhan's corpse once 15 seconds pass without another line from her" do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      skinned_at = Time.now
      allow(Time).to receive(:now).and_return(skinned_at)
      deliver(qizhan_knife_line)

      allow(Time).to receive(:now).and_return(skinned_at + 14)
      lp.dispose_body(loot_game_state)
      expect(sent).to be_empty

      allow(Time).to receive(:now).and_return(skinned_at + 15)
      lp.dispose_body(loot_game_state)
      expect(sent).to eq(['loot #44308409'])
    end

    it 'waits 15 seconds from her latest line, not her first' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      first_line_at = Time.now
      allow(Time).to receive(:now).and_return(first_line_at)
      deliver(qizhan_knife_line)
      allow(Time).to receive(:now).and_return(first_line_at + 4)
      deliver('<a exist="-10609750" noun="Qizhan">Qizhan</a> bends over the <pushBold/><a exist="44308409" noun="moradu">moradu</a>' \
                 '<popBold/>\'s corpse briefly, before plunging <a exist="-10609750" noun="Qizhan">her</a> knife cruelly into the ' \
                 'body and carving out a chunk of its flesh and blood!')

      allow(Time).to receive(:now).and_return(first_line_at + 16)
      lp.dispose_body(loot_game_state)

      expect(sent).to be_empty
    end

    # The first three are raw lines from the logs. 'completes arranging' and
    # 'makes additional cuts' are in the plain-text logs only (Evro 2026-10-30,
    # Gnarta 2026-10-18); here they carry the link the other three show.
    {
      'begins arranging (Mahe, raw)' =>
        ['<a exist="-10314462" noun="Mahe">Mahe</a> begins arranging the <pushBold/><a exist="65031491" noun="moth">moth</a>' \
         '<popBold/>\'s corpse to increase the chance of a high quality prize.', 65031491],
      'kneels down briefly and draws a knife (Qizhan, raw)' => [qizhan_knife_line, 44308409],
      'carving out a chunk (Qizhan, raw)' =>
        ['<a exist="-10609750" noun="Qizhan">Qizhan</a> bends over the <pushBold/><a exist="44308409" noun="moradu">moradu</a>' \
         '<popBold/>\'s corpse briefly, before plunging <a exist="-10609750" noun="Qizhan">her</a> knife cruelly into the ' \
         'body and carving out a chunk of its flesh and blood!', 44308409],
      'completes arranging' =>
        ['<a exist="-10314462" noun="Mahe">Mahe</a> completes arranging the <pushBold/><a exist="40000001" noun="blademaster">' \
         'blademaster</a><popBold/>\'s corpse to increase the chance of a high quality prize.', 40000001],
      'makes additional cuts' =>
        ['<a exist="-10000002" noun="Arklohen">Arklohen</a> kneels over the <pushBold/><a exist="40000002" noun="gryphon">gryphon</a>' \
         '<popBold/>\'s corpse and makes a long, deep incision with his knife.  He makes additional cuts, purposeful but ' \
         'seemingly at random, before standing back up.', 40000002]
    }.each do |label, (raw, corpse_id)|
      it "leaves only corpse ##{corpse_id} alone after: #{label}" do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(corpse_id, 'corpse', nil, dead: true), moradu(44308433)])

        deliver(raw)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #44308433'])
      end
    end

    it 'goes on looting when another player only says, whispers or thinks the words' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      quoted = 'Qizhan begins arranging the <pushBold/><a exist="44308409" noun="moradu">moradu</a><popBold/>\'s corpse'

      [%(<pushStream id="thoughts"/>[General][Mallory] "#{quoted}"<popStream/>),
       %(<preset id='speech'>Mallory says</preset>, "#{quoted}"),
       %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{quoted}"<popStream/>)]
        .each { |line| deliver(line) }
      lp.dispose_body(loot_game_state)

      expect(sent).to eq(['loot #44308409'])
    end

    # The legacy stream (lich-5 with --keep-fe-string) sends no <a exist>
    # links, so a corpse-work line names its corpse only by noun, the way
    # lich-5's dr_legacy_hunt.xml fixture shows other players' corpse lines:
    # "Corwin bends over the moradu's corpse briefly." With no id to go by,
    # every dead creature in the roster is left alone for the same window.
    context 'when the line names no corpse by id (the legacy stream)' do
      legacy_knife_line = "Qizhan kneels down briefly and draws a knife.  She proceeds to make a long, thin cut across the moradu's corpse."

      it 'leaves every corpse in the room alone' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409), moradu(44308433)])

        deliver(legacy_knife_line)
        lp.dispose_body(loot_game_state)

        expect(sent).to be_empty
      end

      it 'loots again once 15 seconds pass without another line' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409), moradu(44308433)])
        skinned_at = Time.now
        allow(Time).to receive(:now).and_return(skinned_at)
        deliver(legacy_knife_line)

        allow(Time).to receive(:now).and_return(skinned_at + 14)
        lp.dispose_body(loot_game_state)
        expect(sent).to be_empty

        allow(Time).to receive(:now).and_return(skinned_at + 15)
        lp.dispose_body(loot_game_state)
        expect(sent).to eq(['loot #44308409'])
      end

      it 'holds up clean-up while the line is fresh' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409)])
        skinned_at = Time.now
        allow(Time).to receive(:now).and_return(skinned_at)
        deliver(legacy_knife_line)
        gs = instance_double(GameState, mob_died: true, npcs: [], finish_killing?: true, need_bundle: false,
                                 finish_spell_casting?: false, stowing?: false)
        allow(gs).to receive(:mob_died=)
        allow(gs).to receive(:next_clean_up_step)
        allow(lp).to receive(:dispose_body)
        allow(lp).to receive(:stow_lootables)
        paused = 0
        allow(lp).to receive(:pause) { allow(Time).to receive(:now).and_return(skinned_at + (paused += 1)) }

        lp.execute(gs)

        expect(paused).to eq(15)
      end

      it 'goes on looting when another player only says, whispers or thinks the words' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409)])
        quoted = "Qizhan begins arranging the moradu's corpse"

        [%(<pushStream id="thoughts"/>[General][Mallory] "#{quoted}"<popStream/>),
         %(<preset id='speech'>Mallory says</preset>, "#{quoted}"),
         %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{quoted}"<popStream/>)]
          .each { |line| deliver(line) }
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #44308409'])
      end
    end

    it 'does not take the skinner for the corpse' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(10609750, 'Qizhan', nil, dead: true), moradu(44308409)])

      deliver(qizhan_knife_line)
      lp.dispose_body(loot_game_state)

      expect(sent).to eq(['loot #10609750'])
    end

    # The first line is Jazriel's search of one corpse, the second Qizhan
    # skinning the other. Read as one string, the first corpse link would be
    # taken for Qizhan's and the second corpse looted.
    it 'reads each line of a server string that carries several' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409), moradu(44308433)])

      deliver('<a exist="-10609868" noun="Jazriel">Jazriel</a> bends over the <pushBold/><a exist="44308433" noun="moradu">' \
                 "moradu</a><popBold/>'s corpse briefly.\n#{qizhan_knife_line}")
      lp.dispose_body(loot_game_state)

      expect(sent).to be_empty
    end

    it 'says in debug mode which corpses it leaves to another player' do
      $debug_mode_ct = true
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])

      deliver(qizhan_knife_line)
      lp.dispose_body(loot_game_state)

      expect(displayed_messages).to include('corpse-track: skip #44308409 (another player is working on it)')
    ensure
      $debug_mode_ct = false
    end

    it 'loots as soon as the mark runs out, without waiting out loot_delay again' do
      lp = started_loot_process
      lp.instance_variable_set(:@loot_delay, 20)
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      skinned_at = Time.now
      allow(Time).to receive(:now).and_return(skinned_at)
      deliver(qizhan_knife_line)
      lp.instance_variable_set(:@loot_timer, skinned_at - 100)

      allow(Time).to receive(:now).and_return(skinned_at + 1)
      lp.dispose_body(loot_game_state)
      allow(Time).to receive(:now).and_return(skinned_at + 15)
      lp.dispose_body(loot_game_state)

      expect(sent).to eq(['loot #44308409'])
    end

    it 'forgets a mark once it runs out' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([])
      skinned_at = Time.now
      allow(Time).to receive(:now).and_return(skinned_at)
      deliver(qizhan_knife_line)

      allow(Time).to receive(:now).and_return(skinned_at + 15)
      lp.dispose_body(loot_game_state)

      expect(lp.instance_variable_get(:@corpses_in_use)).to eq({})
    end

    # With loot_bodies off dispose_body never runs, but the hook still reads
    # every line (the clean-up wait uses the marks), so the hook itself drops
    # marks that have run out. Otherwise every other player's arrange or skin
    # line in a session would stay in the table.
    it 'drops run-out marks as new lines come in, with loot_bodies off' do
      lp = started_loot_process(loot_bodies: false)
      Lich::DragonRealms::Creature._set_room([])
      first_line_at = Time.now
      allow(Time).to receive(:now).and_return(first_line_at)
      (1..500).each { |n| deliver(qizhan_knife_line.sub('44308409', (44_300_000 + n).to_s)) }

      allow(Time).to receive(:now).and_return(first_line_at + 3600)
      deliver(qizhan_knife_line)

      expect(lp.instance_variable_get(:@corpses_in_use)).to eq(44308409 => first_line_at + 3600)
    end

    it 'scopes its hook to the script, so Lich removes it if the script dies' do
      started_loot_process

      expect(DownstreamHook._hook_persist['combat-trainer-corpse-watch']).to be(false)
    end

    it 'passes every line on unchanged' do
      started_loot_process

      expect(DownstreamHook.run(qizhan_knife_line)).to eq(qizhan_knife_line)
    end

    it "does not hold up clean-up for Qizhan's corpse once it has left the room" do
      lp = started_loot_process
      deliver(qizhan_knife_line)
      Lich::DragonRealms::Creature._set_room([moradu(44308433)])
      gs = instance_double(GameState, mob_died: true, npcs: [], finish_killing?: true, need_bundle: false,
                               finish_spell_casting?: false, stowing?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:next_clean_up_step)
      allow(lp).to receive(:dispose_body)
      allow(lp).to receive(:stow_lootables)
      allow(lp).to receive(:pause)

      lp.execute(gs)

      expect(lp).not_to have_received(:pause)
      expect(gs).to have_received(:next_clean_up_step)
    end

    it 'does not hold up clean-up once 15 seconds pass without another line from Qizhan' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      skinned_at = Time.now
      allow(Time).to receive(:now).and_return(skinned_at)
      deliver(qizhan_knife_line)
      allow(Time).to receive(:now).and_return(skinned_at + 15)
      gs = instance_double(GameState, mob_died: true, npcs: [], finish_killing?: true, need_bundle: false,
                               finish_spell_casting?: false, stowing?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:next_clean_up_step)
      allow(lp).to receive(:dispose_body)
      allow(lp).to receive(:stow_lootables)
      allow(lp).to receive(:pause)

      lp.execute(gs)

      expect(lp).not_to have_received(:pause)
    end

    it 'holds up clean-up while Qizhan is still at work on a corpse in the room' do
      lp = started_loot_process
      Lich::DragonRealms::Creature._set_room([moradu(44308409)])
      skinned_at = Time.now
      allow(Time).to receive(:now).and_return(skinned_at)
      deliver(qizhan_knife_line)
      gs = instance_double(GameState, mob_died: true, npcs: [], finish_killing?: true, need_bundle: false,
                               finish_spell_casting?: false, stowing?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:next_clean_up_step)
      allow(lp).to receive(:dispose_body)
      allow(lp).to receive(:stow_lootables)
      paused = 0
      allow(lp).to receive(:pause) { allow(Time).to receive(:now).and_return(skinned_at + (paused += 1)) }

      lp.execute(gs)

      expect(paused).to eq(15)
      expect(gs).to have_received(:next_clean_up_step)
    end

    # A group-mate's search of a corpse is the game line "<player> bends over
    # the <corpse>'s corpse briefly.", with the corpse's exist id in the raw
    # XML. A second search of that corpse only gets "The <mob> has already
    # been searched for that!", so the search is skipped; skinning and
    # dissection of the corpse still work. Real lines: Alexzander's log
    # 2026-12-10 02:57:27 UTC (Fidon searched moth 37699919; Alexzander then
    # dissected and skinned it, and 'loot #37699919' drew "already been
    # searched") and Mahe's 2026-12-10 02:55:06 UTC (Kythkani, moradu 37697432).
    context 'when another player has already searched the corpse' do
      fidon_search_line = '<a exist="-10208088" noun="Fidon">Fidon</a> bends over the <pushBold/>' \
                          '<a exist="37699919" noun="moth">moth</a><popBold/>\'s corpse briefly.'
      kythkani_search_line = '<a exist="-10544759" noun="Kythkani">Kythkani</a> bends over the <pushBold/>' \
                             '<a exist="37697432" noun="moradu">moradu</a><popBold/>\'s corpse briefly.'

      def moth(id) = Lich::DragonRealms::CreatureInstance.new(id, 'moth', 'void-black umbral moth', dead: true)

      it 'does not send loot for the moth Fidon already searched' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moth(37699919)])

        deliver(fidon_search_line)
        lp.dispose_body(loot_game_state)

        expect(sent).to be_empty
      end

      it "searches the room's next corpse on the following pass" do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37697432), moradu(37697440)])

        deliver(kythkani_search_line)
        lp.dispose_body(loot_game_state)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37697440'])
      end

      it 'still skins the moth Fidon searched, and only skips the search' do
        lp = started_loot_process
        lp.instance_variable_set(:@skin, true)
        Lich::DragonRealms::Creature._set_room([moth(37699919)])
        gs = loot_game_state
        allow(gs).to receive(:skinnable?).and_return(true)
        allow(gs).to receive(:need_bundle).and_return(false)

        deliver(fidon_search_line)
        lp.dispose_body(gs)

        expect(sent).to eq(['skin #37699919'])
      end

      it 'skips the search when Fidon searches while we are skinning the moth' do
        lp = started_loot_process
        lp.instance_variable_set(:@skin, true)
        Lich::DragonRealms::Creature._set_room([moth(37699919)])
        gs = loot_game_state
        allow(gs).to receive(:skinnable?).and_return(true)
        allow(gs).to receive(:need_bundle).and_return(false)
        allow(DRC).to receive(:bput) do |command, *_|
          sent << command
          deliver(fidon_search_line) if command == 'skin #37699919'
          'Roundtime'
        end

        lp.dispose_body(gs)

        expect(sent).to eq(['skin #37699919'])
      end

      it 'counts a search seen before the corpse shows in the dead roster' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([])
        deliver(fidon_search_line)
        lp.dispose_body(loot_game_state)

        Lich::DragonRealms::Creature._set_room([moth(37699919)])
        lp.dispose_body(loot_game_state)

        expect(sent).to be_empty
      end

      it 'still searches the moth with a loot type set, as a typed search may find what a plain one left' do
        lp = started_loot_process
        lp.instance_variable_set(:@custom_loot_type, 'treasure')
        Lich::DragonRealms::Creature._set_room([moth(37699919)])

        deliver(fidon_search_line)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37699919 treasure'])
      end

      it "does not take a skinner's 'bends over ... briefly, before plunging' for a search" do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409)])
        carved_at = Time.now
        allow(Time).to receive(:now).and_return(carved_at)
        deliver('<a exist="-10609750" noun="Qizhan">Qizhan</a> bends over the <pushBold/><a exist="44308409" noun="moradu">moradu</a>' \
                   '<popBold/>\'s corpse briefly, before plunging <a exist="-10609750" noun="Qizhan">her</a> knife cruelly into the ' \
                   'body and carving out a chunk of its flesh and blood!')

        allow(Time).to receive(:now).and_return(carved_at + 15)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #44308409'])
      end

      # No other line ending in "'s corpse briefly." turned up in two weeks of
      # December 2026 logs; this one is made up, to pin that only the search
      # wording counts.
      it "goes on searching after another line that ends in \"'s corpse briefly.\"" do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moth(37699919)])

        deliver('<a exist="-10208088" noun="Fidon">Fidon</a> glances at the <pushBold/>' \
                   '<a exist="37699919" noun="moth">moth</a><popBold/>\'s corpse briefly.')
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37699919'])
      end

      it 'goes on searching when another player only says, whispers or thinks the line' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moth(37699919)])

        [%(<pushStream id="thoughts"/>[General][Mallory] "#{fidon_search_line}"<popStream/>),
         %(<preset id='speech'>Mallory says</preset>, "#{fidon_search_line}"),
         %(<pushStream id="whispers"/><preset id="whisper">Mallory whispers,</preset> "#{fidon_search_line}"<popStream/>)]
          .each { |line| deliver(line) }
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37699919'])
      end

      # The legacy stream (lich-5 with --keep-fe-string) sends no <a exist>
      # links, so a search line names its corpse only by noun, the way
      # lich-5's dr_legacy_hunt.xml fixture shows it. With no id there is no
      # telling which corpse was searched, and skipping a corpse nobody
      # searched would lose its loot, so the search is sent as before.
      it 'marks nothing and goes on searching when the search line names no corpse by id (the legacy stream)' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(44308409)])

        deliver("Corwin bends over the moradu's corpse briefly.")
        lp.dispose_body(loot_game_state)

        expect(lp.instance_variable_get(:@corpses_searched_by_others)).to eq({})
        expect(sent).to eq(['loot #44308409'])
      end

      it 'does not take the searcher for the corpse' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(10208088, 'Fidon', nil, dead: true)])

        deliver(fidon_search_line)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #10208088'])
      end

      it 'says in debug mode which search it skips and why' do
        $debug_mode_ct = true
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moth(37699919)])

        deliver(fidon_search_line)
        lp.dispose_body(loot_game_state)

        expect(displayed_messages).to include('corpse-track: skip loot #37699919 (another player already searched it)')
      ensure
        $debug_mode_ct = false
      end

      it 'forgets a search two minutes after it was seen' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([])
        searched_at = Time.now
        allow(Time).to receive(:now).and_return(searched_at)
        deliver(fidon_search_line)

        allow(Time).to receive(:now).and_return(searched_at + 119)
        lp.dispose_body(loot_game_state)
        expect(lp.instance_variable_get(:@corpses_searched_by_others).keys).to eq([37699919])

        allow(Time).to receive(:now).and_return(searched_at + 120)
        lp.dispose_body(loot_game_state)
        expect(lp.instance_variable_get(:@corpses_searched_by_others)).to eq({})
      end

      # With loot_bodies off dispose_body never runs, but the hook still reads
      # every search line, so the hook itself drops searches that have run
      # out. Otherwise every other player's search in a session would stay in
      # the table.
      it 'drops run-out searches as new lines come in, with loot_bodies off' do
        lp = started_loot_process(loot_bodies: false)
        Lich::DragonRealms::Creature._set_room([])
        first_search_at = Time.now
        allow(Time).to receive(:now).and_return(first_search_at)
        (1..500).each { |n| deliver(fidon_search_line.sub('37699919', (37_600_000 + n).to_s)) }

        allow(Time).to receive(:now).and_return(first_search_at + 3600)
        deliver(fidon_search_line)

        expect(lp.instance_variable_get(:@corpses_searched_by_others)).to eq(37699919 => first_search_at + 3600)
      end
    end

    # A teammate's kill: the game answers 'loot #<id>' by moving us over to the
    # corpse ("... and get ready to search it!", with a roundtime), and then
    # usually searches it by itself. Looting again after that only draws "has
    # already been searched" or, once the searched corpse has decayed, "I could
    # not find what you were referring to." Real lines: a hunter's log beside
    # Mailicyian, 2026-12-10 02:55:36-38 UTC, jeol moradu 37702776. The game's
    # search came 0.9 s into the 3 s roundtime; the 'loot #37702776' sent after
    # the roundtime drew "I could not find what you were referring to."
    context "when the game moves us over to a teammate's kill to search it" do
      get_ready_line = "You move over to Mailicyian's kill, a jeol moradu, and get ready to search it!"
      roundtime_line = 'Roundtime: 3 sec.'
      feint_line = '* A jeol moradu feints to the side at you.  You knock aside nearly all the sword ' \
                   'with a Dwarven iron bracer studded with kertig spikes.  '
      search_line = 'You search the jeol moradu.'
      trunk_line = 'The moradu was carrying a poorly made driftwood trunk!'
      not_found_line = 'I could not find what you were referring to.'

      # Answers each command with the next group of lines: they arrive (Flags
      # see them), and bput returns the text the first matching line matched,
      # the way lich-5 DRC.bput does. Each reply starts a new roundtime.
      def game_replies(*replies)
        allow(DRC).to receive(:bput) do |command, *patterns|
          sent << command
          @roundtime_over = false
          lines = replies.shift || []
          lines.each { |line| deliver(line) }
          game_reply(lines, patterns)
        end
      end

      # What the game sends while the script waits after the move: the
      # during_roundtime lines arrive during the first pause before the
      # reply's roundtime is over (waitrt?); each after_roundtime group during
      # the next pause after it. Returns the seconds paused once a reply's
      # roundtime was over.
      def game_while_waiting(lp, during_roundtime: [], after_roundtime: [])
        paused_after_roundtime = []
        allow(lp).to receive(:waitrt?) { @roundtime_over = true }
        allow(lp).to receive(:pause) do |seconds = 1|
          if @roundtime_over
            paused_after_roundtime << seconds
            (after_roundtime.shift || []).each { |line| deliver(line) }
          else
            during_roundtime.each { |line| deliver(line) }
            during_roundtime = []
          end
        end
        paused_after_roundtime
      end

      it "does not loot Mailicyian's moradu again when the game searches it during the roundtime" do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [not_found_line])
        game_while_waiting(lp, during_roundtime: [feint_line, search_line, trunk_line])

        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776'])
        expect(lp.instance_variable_get(:@looted_corpse_ids)).to eq([37702776])
      end

      it 'does not loot again when the search comes just after the roundtime, and stops watching then' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [not_found_line])
        paused_after_roundtime = game_while_waiting(lp, during_roundtime: [feint_line],
                                                        after_roundtime: [[], [search_line, trunk_line]])

        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776'])
        expect(paused_after_roundtime).to eq([0.25, 0.25])
      end

      it 'does not loot again when the search comes in the last quarter second of the wait' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [not_found_line])
        game_while_waiting(lp, during_roundtime: [feint_line], after_roundtime: [[], [], [], [search_line, trunk_line]])

        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776'])
      end

      it 'loots once more when no search has come a second after the roundtime' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [search_line, trunk_line])
        paused_after_roundtime = game_while_waiting(lp, during_roundtime: [feint_line])

        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776', 'loot #37702776'])
        expect(paused_after_roundtime.sum).to eq(1)
        expect(lp.instance_variable_get(:@looted_corpse_ids)).to eq([37702776])
      end

      it 'does not take the search of the corpse looted before for a search of this one' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776), moradu(37702790)])
        game_replies([search_line, trunk_line], [get_ready_line, roundtime_line], [not_found_line])
        game_while_waiting(lp, during_roundtime: [feint_line])

        lp.dispose_body(loot_game_state)
        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776', 'loot #37702790', 'loot #37702790'])
      end

      it 'does not take speech or ESP quoting the search line for the search' do
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [search_line, trunk_line])
        game_while_waiting(lp, during_roundtime: [%(<preset id='speech'>Mailicyian says</preset>, "You search the jeol moradu."),
                                                  %(<pushStream id="thoughts"/>[General][Mallory] "You search the jeol moradu."<popStream/>)])

        lp.dispose_body(loot_game_state)

        expect(sent).to eq(['loot #37702776', 'loot #37702776'])
      end

      it 'says in debug mode when it loots again because no search came' do
        $debug_mode_ct = true
        lp = started_loot_process
        Lich::DragonRealms::Creature._set_room([moradu(37702776)])
        game_replies([get_ready_line, roundtime_line], [search_line, trunk_line])
        game_while_waiting(lp)

        lp.dispose_body(loot_game_state)

        expect(displayed_messages).to include("corpse-track: no search of #37702776 after 'get ready to search it'; looting it again")
      ensure
        $debug_mode_ct = false
      end
    end
  end

  # DRRoom.dead_npcs (room-objs names) and Creature.in_room(:dead) (the
  # <crtrStatus> roster) can disagree. Corpse presence follows the roster, the
  # same feed the loot target comes from: with no roster corpse there is no id
  # to loot, and a bare `loot` mostly drew "I could not find what you were
  # referring to." in hunting logs.
  describe 'corpse presence follows the Creature roster' do
    def presence_game_state
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      gs
    end

    after(:each) { $debug_mode_ct = false }

    it 'sends no loot at all when DRRoom.dead_npcs lists a body but the roster has no corpse' do
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([])
      allow(DRC).to receive(:bput).and_return('I could not find what you were referring to.')
      gs = presence_game_state
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(true)

      lp.dispose_body(gs)

      expect(DRC).not_to have_received(:bput)
      expect(gs).not_to have_received(:mob_died=)
      expect(Lich::DragonRealms::Creature._in_room_filters).to eq([[:dead]])
    end

    it 'clears the last ritual when the roster has no corpse, whatever DRRoom.dead_npcs says' do
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([])
      lp = build_dispose_loot(last_ritual: 'consume')

      lp.dispose_body(presence_game_state)

      expect(lp.instance_variable_get(:@last_ritual)).to be_nil
    end

    it 'loots the roster corpse by id when DRRoom.dead_npcs is empty' do
      DRRoom.dead_npcs = []
      Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(9, 'moth', 'a void-black umbral moth', dead: true)])
      allow(DRC).to receive(:bput).and_return('You search')
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(false)

      lp.dispose_body(presence_game_state)

      expect(DRC).to have_received(:bput).with('loot #9', any_args)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to eq([9])
    end

    it 'says in debug mode what each feed holds when DRRoom.dead_npcs lists a body the roster lacks' do
      $debug_mode_ct = true
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([])

      build_dispose_loot.dispose_body(presence_game_state)

      expect(displayed_messages).to include('corpse feeds disagree: Creature roster [] vs DRRoom.dead_npcs ["moth"]; going by the roster')
    end

    it 'says in debug mode what each feed holds when the roster has a corpse DRRoom.dead_npcs lacks' do
      $debug_mode_ct = true
      DRRoom.dead_npcs = []
      Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(9, 'moth', 'a void-black umbral moth', dead: true)])
      allow(DRC).to receive(:bput).and_return('You search')
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(false)

      lp.dispose_body(presence_game_state)

      expect(displayed_messages).to include('corpse feeds disagree: Creature roster ["#9 moth"] vs DRRoom.dead_npcs []; going by the roster')
    end

    it 'prints no disagreement line in debug mode when both feeds have a body' do
      $debug_mode_ct = true
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(9, 'moth', 'a void-black umbral moth', dead: true)])
      allow(DRC).to receive(:bput).and_return('You search')
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(false)

      lp.dispose_body(presence_game_state)

      expect(displayed_messages.grep(/corpse feeds disagree/)).to be_empty
    end

    it 'prints no disagreement line outside debug mode, even when the feeds disagree' do
      $debug_mode_ct = false
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([])

      build_dispose_loot.dispose_body(presence_game_state)

      expect(displayed_messages).to be_empty
    end

    # The clean-up wait in #execute holds off while another player works a
    # corpse; with no roster corpse there is nothing left to wait for.
    it 'does not wait in clean-up for a corpse another player was working when the roster has no corpse' do
      DRRoom.dead_npcs = ['moth']
      Lich::DragonRealms::Creature._set_room([])
      gs = instance_double(GameState, mob_died: true, npcs: [], finish_killing?: true, need_bundle: false,
                               finish_spell_casting?: false, stowing?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:next_clean_up_step)
      lp = build_dispose_loot(dump_timer: Time.now, dump_junk: false, dump_item_count: 10, autoloot_container: nil,
                              corpses_in_use: { 9 => Time.now })
      allow(lp).to receive(:dispose_body)
      allow(lp).to receive(:stow_lootables)
      allow(lp).to receive(:pause)

      lp.execute(gs)

      expect(lp).not_to have_received(:pause)
      expect(gs).to have_received(:next_clean_up_step)
    end
  end

  # The roster holds the living creatures of the room as well as the dead
  # ones; only a creature the roster reports dead is a corpse to loot.
  describe 'corpse lookup skips the living creatures on the roster' do
    def living_room_game_state
      gs = instance_double(GameState, blessed_room: false, necro_casting?: false)
      allow(gs).to receive(:mob_died=)
      allow(gs).to receive(:sheath_whirlwind_offhand)
      allow(gs).to receive(:wield_whirlwind_offhand)
      gs
    end

    it 'loots the corpse by id and not the living creature listed ahead of it' do
      Lich::DragonRealms::Creature._set_room([
                                               Lich::DragonRealms::CreatureInstance.new(8, 'moth', 'a void-black umbral moth'),
                                               Lich::DragonRealms::CreatureInstance.new(9, 'moth', 'a void-black umbral moth', dead: true)
                                             ])
      allow(DRC).to receive(:bput).and_return('You search')
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(false)

      lp.dispose_body(living_room_game_state)

      expect(DRC).to have_received(:bput).once
      expect(DRC).to have_received(:bput).with('loot #9', any_args)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to eq([9])
    end

    it 'sends no loot when every creature on the roster is still alive' do
      Lich::DragonRealms::Creature._set_room([Lich::DragonRealms::CreatureInstance.new(8, 'moth', 'a void-black umbral moth')])
      allow(DRC).to receive(:bput).and_return('You search')
      gs = living_room_game_state
      lp = build_dispose_loot(last_rites: false)
      allow(lp).to receive(:check_rituals?).and_return(false)

      lp.dispose_body(gs)

      expect(DRC).not_to have_received(:bput)
      expect(gs).not_to have_received(:mob_died=)
      expect(lp.instance_variable_get(:@looted_corpse_ids)).to be_empty
    end
  end

  describe 'corpse-existence gates' do
    def gate_game_state
      gs = instance_double(GameState)
      allow(gs).to receive(:skinnable?).and_return(true)
      allow(gs).to receive(:necro_casting?).and_return(false)
      allow(gs).to receive(:need_bundle).and_return(false)
      gs
    end

    def build_gate_loot
      lp = LootProcess.allocate
      { skin: true, arrange_for_dissect: true, arrange_count: 1, arrange_all: false,
        arrange_types: {}, tie_bundle: false, skinned_corpse_ids: [], untyped_arrange_nouns: [] }.each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      lp
    end

    it 'arrange_mob does nothing once the corpse has left the room (looted/decayed)' do
      Lich::DragonRealms::Creature._set_room([])
      allow(DRC).to receive(:bput)
      build_gate_loot.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(DRC).not_to have_received(:bput)
    end

    it 'arrange_mob targets the corpse by id while it is still present' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You complete arranging')
      build_gate_loot.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(DRC).to have_received(:bput).with('arrange #111 for skin', any_args)
    end

    it 'arrange_mob keeps the id target in the all-variant' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('You complete arranging')
      lp = build_gate_loot
      lp.instance_variable_set(:@arrange_all, true)
      lp.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(DRC).to have_received(:bput).with('arrange all #111 for skin', any_args)
    end

    # "That creature cannot" be arranged for that type -> retry generically, but
    # still against the same corpse id (not a bare arrange).
    it 'arrange_mob retries the id target without the type clause' do
      Lich::DragonRealms::Creature._set_room([corpse])
      responses = ['That creature cannot', 'You complete arranging']
      allow(DRC).to receive(:bput) { responses.shift }
      build_gate_loot.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(DRC).to have_received(:bput).with('arrange #111', any_args)
    end

    it 'check_skinning does nothing once the corpse has left the room' do
      Lich::DragonRealms::Creature._set_room([])
      allow(DRC).to receive(:bput)
      build_gate_loot.send(:check_skinning, 'rat', gate_game_state, corpse)
      expect(DRC).not_to have_received(:bput)
    end

    it 'check_skinning targets the corpse by id while it is still present' do
      Lich::DragonRealms::Creature._set_room([corpse])
      # DRC.bput returns the matched substring from the game line ("Roundtime"),
      # not the matcher -- stub it realistically so the case-insensitive branch
      # is exercised.
      allow(DRC).to receive(:bput).and_return('Roundtime')
      build_gate_loot.send(:check_skinning, 'rat', gate_game_state, corpse)
      expect(DRC).to have_received(:bput).with('skin #111', any_args)
    end

    # A looted corpse lingers dead in the roster for ~6-7s until it decays, so
    # corpse_present? stays true; per-id tracking is what stops the redundant
    # arrange/skin passes ("...already been skinned, there's no point.").
    it 'check_skinning records the corpse id after a successful skin' do
      Lich::DragonRealms::Creature._set_room([corpse])
      # Realistic bput return: the matched substring from "Roundtime: 2 sec.".
      # (A stub of 'roundtime' would mask a regression to `when 'roundtime'`.)
      allow(DRC).to receive(:bput).and_return('Roundtime')
      lp = build_gate_loot
      lp.send(:check_skinning, 'rat', gate_game_state, corpse)
      expect(lp.instance_variable_get(:@skinned_corpse_ids)).to include(111)
    end

    it 'check_skinning records the id and stops on "already been skinned"' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('already been skinned')
      lp = build_gate_loot
      lp.send(:check_skinning, 'rat', gate_game_state, corpse)
      expect(lp.instance_variable_get(:@skinned_corpse_ids)).to include(111)
    end

    it 'check_skinning does not re-skin a corpse already recorded as skinned' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput)
      lp = build_gate_loot
      lp.instance_variable_set(:@skinned_corpse_ids, [corpse.id])
      lp.send(:check_skinning, 'rat', gate_game_state, corpse)
      expect(DRC).not_to have_received(:bput).with(/\Askin/, any_args)
    end

    it 'arrange_mob skips a corpse already recorded as skinned' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput)
      lp = build_gate_loot
      lp.instance_variable_set(:@skinned_corpse_ids, [corpse.id])
      lp.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(DRC).not_to have_received(:bput)
    end

    it 'arrange_mob records the id and stops on "already been skinned"' do
      Lich::DragonRealms::Creature._set_room([corpse])
      allow(DRC).to receive(:bput).and_return('already been skinned')
      lp = build_gate_loot
      lp.send(:arrange_mob, 'rat', gate_game_state, corpse)
      expect(lp.instance_variable_get(:@skinned_corpse_ids)).to include(111)
    end
  end

  # "arrange #id for skin" on a creature that has no skin answers "That
  # creature cannot produce skins." and arranges nothing; arrange_mob then
  # falls back to a plain "arrange #id". The game gives the same answer for
  # every corpse of that creature, so once a noun has said it, later corpses
  # of that noun go straight to the plain arrange instead of spending a
  # command on the refused one first. Real lines: Mahe's log 2026-12-10
  # 00:29:37 NZDT (void-black umbral moth 33946259).
  describe 'creature that cannot produce the arrange type' do
    include GameLineFeed

    moth_refusal = 'That creature cannot produce skins.'
    moth_arranged = "You begin to arrange the moth's corpse in a manner that, while making the process of " \
                    'obtaining a part more difficult, guarantees a greater reward.'

    let(:sent) { [] }

    after(:each) { DownstreamHook.remove(LootProcess::CORPSE_WATCH_HOOK) }

    # A LootProcess built by its own initialize, so the state arrange_mob reads
    # is whatever the real constructor sets up.
    def skinning_loot_process(skinning)
      $test_data = OpenStruct.new(spells: OpenStruct.new(rituals: {}), items: OpenStruct.new(gem_nouns: []))
      settings = OpenStruct.new(skinning: skinning, thanatology: { 'ritual_type' => 'cycle' }, zombie: {}, bonebug: {},
                                necromancer_healing: {}, loot_bodies: true, loot_delay: 0)
      LootProcess.new(settings, double('EquipmentManager', stow_weapon: nil, wield_weapon?: nil, is_listed_item?: false))
    end

    def skinnable_game_state
      instance_double(GameState, skinnable?: true, necro_casting?: false)
    end

    # Answer each command with the line listed for its exact text, picked as
    # GameLineFeed#game_reply picks it. Stops a runaway loop instead of hanging.
    def game_answers(map)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        raise "arrange loop did not stop: #{sent.first(4).inspect}..." if sent.size > 8

        game_reply([map.fetch(command, '')], patterns)
      end
    end

    def moth(id) = Lich::DragonRealms::CreatureInstance.new(id, 'moth', 'void-black umbral moth', dead: true)

    it 'arranges the second moth plainly at once after the first moth said it cannot produce skins' do
      first = moth(33_946_259)
      second = moth(33_946_260)
      Lich::DragonRealms::Creature._set_room([first, second])
      lp = skinning_loot_process('skin' => true, 'arrange_count' => 1)
      game_answers('arrange #33946259 for skin' => moth_refusal, 'arrange #33946259' => moth_arranged,
                   'arrange #33946260 for skin' => moth_refusal, 'arrange #33946260' => moth_arranged)

      lp.send(:arrange_mob, 'moth', skinnable_game_state, first)
      lp.send(:arrange_mob, 'moth', skinnable_game_state, second)

      expect(sent).to eq(['arrange #33946259 for skin', 'arrange #33946259', 'arrange #33946260'])
    end

    it 'still asks a different creature for skins after the moth refused' do
      moth_corpse = moth(33_946_259)
      rat_corpse = Lich::DragonRealms::CreatureInstance.new(111, 'rat', 'a giant rat', dead: true)
      Lich::DragonRealms::Creature._set_room([moth_corpse, rat_corpse])
      lp = skinning_loot_process('skin' => true, 'arrange_count' => 1)
      game_answers('arrange #33946259 for skin' => moth_refusal, 'arrange #33946259' => moth_arranged,
                   'arrange #111 for skin' => 'You begin to arrange the rat\'s corpse.')

      lp.send(:arrange_mob, 'moth', skinnable_game_state, moth_corpse)
      lp.send(:arrange_mob, 'rat', skinnable_game_state, rat_corpse)

      expect(sent.last).to eq('arrange #111 for skin')
    end

    it 'keeps the all-variant for a moth already known to refuse skins' do
      first = moth(33_946_259)
      second = moth(33_946_260)
      Lich::DragonRealms::Creature._set_room([first, second])
      lp = skinning_loot_process('skin' => true, 'arrange_all' => true)
      game_answers('arrange all #33946259 for skin' => moth_refusal, 'arrange all #33946259' => moth_arranged,
                   'arrange all #33946260' => moth_arranged)

      lp.send(:arrange_mob, 'moth', skinnable_game_state, first)
      lp.send(:arrange_mob, 'moth', skinnable_game_state, second)

      expect(sent).to eq(['arrange all #33946259 for skin', 'arrange all #33946259', 'arrange all #33946260'])
    end

    it 'still spends every configured arrange on a moth already known to refuse skins' do
      first = moth(33_946_259)
      second = moth(33_946_260)
      Lich::DragonRealms::Creature._set_room([first, second])
      lp = skinning_loot_process('skin' => true, 'arrange_count' => 2)
      game_answers('arrange #33946259 for skin' => moth_refusal, 'arrange #33946259' => moth_arranged,
                   'arrange #33946260' => moth_arranged)

      lp.send(:arrange_mob, 'moth', skinnable_game_state, first)
      lp.send(:arrange_mob, 'moth', skinnable_game_state, second)

      expect(sent).to eq(['arrange #33946259 for skin', 'arrange #33946259', 'arrange #33946259',
                          'arrange #33946260', 'arrange #33946260'])
    end

    it 'gives up on the corpse instead of looping when the plain arrange is refused too' do
      first = moth(33_946_259)
      Lich::DragonRealms::Creature._set_room([first])
      lp = skinning_loot_process('skin' => true, 'arrange_count' => 1)
      game_answers('arrange #33946259 for skin' => moth_refusal, 'arrange #33946259' => moth_refusal)

      lp.send(:arrange_mob, 'moth', skinnable_game_state, first)

      expect(sent).to eq(['arrange #33946259 for skin', 'arrange #33946259'])
    end
  end

  # The first skin of a run makes a bundle from the rope and wears it. When
  # the game refuses ("You can't wear any more items like that."), the bundle
  # used to stay in hand, so the hand cleanup at the end of check_skinning
  # dropped it with the skin inside, and every later skin followed it with
  # no message.
  describe 'bundle that cannot be worn' do
    include GameLineFeed

    let(:events) { [] }

    def bundle_game_state
      need_bundle = true
      gs = instance_double(GameState, skinnable?: true, necro_casting?: false)
      allow(gs).to receive(:need_bundle) { need_bundle }
      allow(gs).to receive(:need_bundle=) { |value| need_bundle = value }
      allow(gs).to receive(:summoned_info).and_return(nil)
      allow(gs).to receive(:weapon_skill).and_return('Small Edged')
      allow(gs).to receive(:weapon_name).and_return('steel iltesh')
      allow(gs).to receive(:next_clean_up_step)
      gs
    end

    def build_bundle_loot(**overrides)
      lp = LootProcess.allocate
      equipment = double('EquipmentManager', is_listed_item?: false)
      allow(equipment).to receive(:stow_weapon) { $right_hand = nil }
      allow(equipment).to receive(:wield_weapon?) { $right_hand = 'steel iltesh' }
      { skin: true, tie_bundle: true, skinned_corpse_ids: [], loot_bodies: false, equipment_manager: equipment }
        .merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      lp
    end

    # The game's side of the first kill in the report's log: no bundle yet,
    # the hide lands in the free hand, BUNDLE wraps it with the rope.
    # tap_line is the game's reply to TAP MY BUNDLE. It is matched against the
    # patterns the code passes, as lich-5's bput does; a line none of them
    # matches returns '' as a bput timeout would (recorded as :tap_timeout).
    def play_first_skin(wear_reply_ok: true, stow_ok: true, tap_line: 'I could not find what you were referring to.')
      events.clear
      allow(DRC).to receive(:bput) do |command, *patterns|
        case command
        when 'tap my bundle'
          reply = game_reply([tap_line], patterns)
          events << :tap_timeout if reply.empty?
          reply
        when /\Askin #/
          $left_hand = 'marble hide'
          'Roundtime'
        when 'bundle'
          $left_hand = 'lumpy bundle'
          $right_hand = nil
          'You bundle'
        when 'tie my bundle'
          events << :tie
          $left_hand = 'tight bundle' if $left_hand == 'lumpy bundle'
          'you tie the bundle'
        when 'adjust my bundle' then 'You adjust your tight bundle so that you can more easily and more quickly fit in additional skins.'
        else 'Roundtime'
        end
      end
      allow(DRCI).to receive(:get_item_if_not_held?).with('bundling rope') { $right_hand = 'bundling rope' }
      allow(DRCI).to receive(:wear_item?).with('bundle') do
        $left_hand = nil if wear_reply_ok
        wear_reply_ok
      end
      allow(DRCI).to receive(:put_away_item?).with('bundle') do
        events << :stow
        $left_hand = nil if stow_ok
        stow_ok
      end
      allow(DRCI).to receive(:dispose_trash)
    end

    before(:each) do
      Lich::DragonRealms::Creature._set_room([corpse])
      DRRoom.dead_npcs = ['rat']
      $left_hand = nil
      $right_hand = 'steel iltesh'
      allow(self).to receive(:pause)
      allow(self).to receive(:waitrt?)
    end

    it 'stows the bundle instead of dropping it when the game will not let it be worn' do
      play_first_skin(wear_reply_ok: false)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(DRCI).to have_received(:put_away_item?).with('bundle')
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it 'says why skins will be left behind' do
      play_first_skin(wear_reply_ok: false)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(DRC).to have_received(:message).with(/Could not wear your bundle.*Stowed the bundle instead.*WEAR BUNDLE/)
    end

    it 'ties the bundle before stowing it when tie_bundle is set' do
      play_first_skin(wear_reply_ok: false)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(events).to eq(%i[tie tie stow])
    end

    it 'says the bundle will be dropped when it cannot be stowed either' do
      play_first_skin(wear_reply_ok: false, stow_ok: false)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(DRC).to have_received(:message).with(/Could not stow it either, so it will be dropped/)
    end

    it 'neither stows nor warns when the bundle is worn' do
      play_first_skin(wear_reply_ok: true)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(DRCI).not_to have_received(:put_away_item?)
      expect(DRC).not_to have_received(:message).with(/bundle/)
      expect(DRCI).not_to have_received(:dispose_trash)
    end

    it 'names TOGGLE BUNDLE for a taken shoulder' do
      play_first_skin(wear_reply_ok: false)
      build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
      expect(DRC).to have_received(:message).with(/TOGGLE BUNDLE/)
    end

    # The next run starts with need_bundle again and taps the bundle the last
    # run stowed. That reply matched none of the patterns, so the tap waited
    # out bput's timeout mid-combat, and with a rope at hand another one-skin
    # bundle was made and stowed beside it; a stowed tight bundle cleared
    # need_bundle silently, and every skin was dropped with no word.
    context 'on a later run, with the bundle in a container' do
      ['You tap a lumpy bundle inside your heavy silk duffel bag.',
       'You tap a tight bundle inside your multi-strapped carryall.'].each do |line|
        it "answers \"#{line}\" without waiting out a timeout" do
          play_first_skin(tap_line: line)
          build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
          expect(events).not_to include(:tap_timeout)
        end

        it "says the bundle is in a container for \"#{line}\"" do
          play_first_skin(tap_line: line)
          build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
          expect(DRC).to have_received(:message).with(/Your bundle is in a container, not worn.*WEAR BUNDLE/)
        end

        it "makes no new bundle beside it for \"#{line}\"" do
          gs = bundle_game_state
          play_first_skin(tap_line: line)
          build_bundle_loot.send(:check_skinning, 'rat', gs, corpse)
          expect(gs.need_bundle).to be false
          expect(DRC).not_to have_received(:bput).with('bundle', any_args)
          expect(DRCI).not_to have_received(:get_item_if_not_held?)
        end
      end

      it 'still ties a worn lumpy bundle rather than treating it as stowed' do
        play_first_skin(tap_line: 'You tap a lumpy bundle that you are wearing.')
        build_bundle_loot.send(:check_skinning, 'rat', bundle_game_state, corpse)
        expect(events).to include(:tie)
        expect(DRC).not_to have_received(:message).with(/in a container/)
      end
    end

    context 'once the first skin is in hand' do
      it 'stops wanting a bundle after the bundle is made and worn' do
        game_state = bundle_game_state
        play_first_skin(wear_reply_ok: true)

        build_bundle_loot.send(:check_skinning, 'rat', game_state, corpse)

        expect(game_state.need_bundle).to be false
      end

      context 'with no bundling rope at hand' do
        # As play_first_skin, but the rope cannot be found, and throwing an
        # item away empties the hand that held it.
        def play_ropeless_skin
          play_first_skin
          allow(DRCI).to receive(:get_item_if_not_held?).with('bundling rope').and_return(false)
          allow(DRCI).to receive(:dispose_trash) do |item|
            events << [:dispose, item]
            $left_hand = nil if item && $left_hand == item
          end
        end

        it 'stops wanting a bundle' do
          game_state = bundle_game_state
          play_ropeless_skin

          build_bundle_loot.send(:check_skinning, 'rat', game_state, corpse)

          expect(game_state.need_bundle).to be false
          expect(DRC).not_to have_received(:bput).with('bundle', any_args)
        end

        it 'throws the skin away once, before wielding the weapon again' do
          play_ropeless_skin
          loot = build_bundle_loot
          allow(loot.instance_variable_get(:@equipment_manager)).to receive(:wield_weapon?) do
            events << :wield
            $right_hand = 'steel iltesh'
          end

          loot.send(:check_skinning, 'rat', bundle_game_state, corpse)

          expect(events.count([:dispose, 'marble hide'])).to eq(1)
          expect(events.index([:dispose, 'marble hide'])).to be < events.index(:wield)
        end
      end
    end
  end

  # Replies that end arranging or dissecting a corpse, and the settings that
  # keep either from starting. 'Arrange what', the other arrange replies and
  # 'With less concern than you'd give a fresh corpse' are the script's own
  # matcher text, not captured game lines. The moth arrange line is Mahe's
  # (2026-12-10, void-black umbral moth 33946259).
  describe 'arrange and dissect edge replies' do
    include GameLineFeed

    let(:sent) { [] }
    let(:moth_corpse) { Lich::DragonRealms::CreatureInstance.new(33_946_259, 'moth', 'void-black umbral moth', dead: true) }

    def edge_loot(**overrides)
      lp = LootProcess.allocate
      { skin: true, dissect: true, dissect_for_thanatology: false, arrange_for_dissect: true, arrange_count: 1,
        arrange_all: false, arrange_types: {}, dissect_cycle_skills: ['First Aid'], dissect_retry_once: false,
        skinned_corpse_ids: [], dissected_corpse_ids: [], untyped_arrange_nouns: [] }
        .merge(overrides).each { |k, v| lp.instance_variable_set(:"@#{k}", v) }
      lp
    end

    def edge_game_state(necro_casting: false)
      game_state = instance_double(GameState, skinnable?: true, dissectable?: true, necro_casting?: necro_casting)
      allow(game_state).to receive(:construct)
      allow(game_state).to receive(:undissectable)
      allow(game_state).to receive(:unskinnable)
      game_state
    end

    # Answers every command with +line+, picked against the patterns it is
    # sent with as DRC.bput picks it. Stops a loop that never ends.
    def every_command_answered_with(line)
      allow(DRC).to receive(:bput) do |command, *patterns|
        sent << command
        raise "still sending after #{sent.size} commands: #{sent.inspect}" if sent.size > 8

        game_reply([line], patterns)
      end
    end

    before(:each) do
      Lich::DragonRealms::Creature._set_room([corpse, moth_corpse])
      allow(DRSkill).to receive(:getxp).and_return(0)
    end

    describe '#arrange_mob' do
      it 'sends no arrange with arrange_count 0, the profile default' do
        every_command_answered_with('You complete arranging')

        edge_loot(arrange_count: 0).arrange_mob('rat', edge_game_state, corpse)

        expect(sent).to be_empty
      end

      it 'sends no arrange while a necromancer spell is being cast' do
        every_command_answered_with('You complete arranging')

        edge_loot.arrange_mob('rat', edge_game_state(necro_casting: true), corpse)

        expect(sent).to be_empty
      end

      it "arranges for the type arrange_types gives the creature's noun" do
        every_command_answered_with('You complete arranging')

        edge_loot(arrange_types: { 'rat' => 'part' }).arrange_mob('rat', edge_game_state, corpse)

        expect(sent).to eq(['arrange #111 for part'])
      end

      it 'arranges again up to arrange_count while the game says it has begun' do
        every_command_answered_with("You begin to arrange the moth's corpse in a manner that, while making the process " \
                                    'of obtaining a part more difficult, guarantees a greater reward.')

        edge_loot(arrange_count: 3).arrange_mob('moth', edge_game_state, moth_corpse)

        expect(sent).to eq(['arrange #33946259 for skin', 'arrange #33946259 for skin', 'arrange #33946259 for skin'])
      end

      ['Arrange what?',
       'You complete arranging',
       'That has already been arranged',
       'You make a serious mistake in the arranging process'].each do |line|
        it "stops arranging after '#{line}' with arrange_count 3" do
          every_command_answered_with(line)

          edge_loot(arrange_count: 3).arrange_mob('rat', edge_game_state, corpse)

          expect(sent).to eq(['arrange #111 for skin'])
        end
      end
    end

    describe '#dissected? and the locked skills' do
      it 'sends no dissect and returns false once First Aid is locked' do
        allow(DRSkill).to receive(:getxp).with('First Aid').and_return(34)
        every_command_answered_with('You succeed in dissecting the corpse')

        result = edge_loot.dissected?(corpse, edge_game_state)

        expect(sent).to be_empty
        expect(result).to be false
      end

      it 'still dissects with First Aid at 33' do
        allow(DRSkill).to receive(:getxp).with('First Aid').and_return(33)
        every_command_answered_with('You succeed in dissecting the corpse')

        result = edge_loot.dissected?(corpse, edge_game_state)

        expect(sent).to eq(['dissect #111'])
        expect(result).to be true
      end

      context 'with dissect_for_thanatology set' do
        it 'sends no dissect once First Aid and Thanatology are both locked' do
          allow(DRSkill).to receive(:getxp).with('First Aid').and_return(34)
          allow(DRSkill).to receive(:getxp).with('Thanatology').and_return(34)
          every_command_answered_with('You succeed in dissecting the corpse')

          result = edge_loot(dissect_for_thanatology: true).dissected?(corpse, edge_game_state)

          expect(sent).to be_empty
          expect(result).to be false
        end

        it 'still dissects with First Aid locked while Thanatology is not' do
          allow(DRSkill).to receive(:getxp).with('First Aid').and_return(34)
          allow(DRSkill).to receive(:getxp).with('Thanatology').and_return(33)
          every_command_answered_with('You succeed in dissecting the corpse')

          edge_loot(dissect_for_thanatology: true).dissected?(corpse, edge_game_state)

          expect(sent).to eq(['dissect #111'])
        end

        it 'still dissects with Thanatology locked while First Aid is not' do
          allow(DRSkill).to receive(:getxp).with('First Aid').and_return(33)
          allow(DRSkill).to receive(:getxp).with('Thanatology').and_return(34)
          every_command_answered_with('You succeed in dissecting the corpse')

          edge_loot(dissect_for_thanatology: true).dissected?(corpse, edge_game_state)

          expect(sent).to eq(['dissect #111'])
        end
      end
    end

    describe '#dissected? on the necromancer dissect reply' do
      it "records the corpse as dissected on 'With less concern than you'd give a fresh corpse'" do
        every_command_answered_with("With less concern than you'd give a fresh corpse")
        loot = edge_loot

        result = loot.dissected?(corpse, edge_game_state)

        expect(result).to be true
        expect(loot.instance_variable_get(:@dissected_corpse_ids)).to eq([111])
      end
    end
  end
end

# TrainerProcess#observe: reads the telescope's lines from DRCMM.peer_telescope
# against the constellations data.
RSpec.describe TrainerProcess, '#observe' do
  let(:trainer) do
    TrainerProcess.allocate.tap do |tp|
      tp.instance_variable_set(:@telescope_name, 'telescope')
      tp.instance_variable_set(:@telescope_storage, {})
      tp.instance_variable_set(:@training_abilities, { 'Astro' => 60, 'Hunt' => 60 })
    end
  end

  before(:each) do
    ct_setup
    $test_data = {
      constellations: OpenStruct.new(
        observe_full_messages: ["You believe you've learned", 'Too many futures'],
        observe_injured_messages: ['The pain is too much', 'Your vision is too fuzzy']
      )
    }
    allow(trainer).to receive(:check_predict)
    allow(trainer).to receive(:waitrt?)
  end

  it 'predicts when any peer line says the pool is full' do
    allow(DRCMM).to receive(:peer_telescope)
      .and_return(['You peer through the telescope.', "You believe you've learned all that you can about survival."])
    trainer.send(:observe)
    expect(trainer).to have_received(:check_predict)
    expect(trainer.instance_variable_get(:@training_abilities)).to include('Astro')
  end

  it 'stops training Astro when any peer line says it is injured' do
    allow(DRCMM).to receive(:peer_telescope).and_return(['Your vision is too fuzzy to make anything out.'])
    trainer.send(:observe)
    expect(trainer).not_to have_received(:check_predict)
    expect(trainer.instance_variable_get(:@training_abilities)).to eq({ 'Hunt' => 60 })
  end

  it 'does neither when the peer learned something but the pool is not full' do
    allow(DRCMM).to receive(:peer_telescope).and_return(['You learned something useful from your observation.'])
    trainer.send(:observe)
    expect(trainer).not_to have_received(:check_predict)
    expect(trainer.instance_variable_get(:@training_abilities)).to include('Astro')
  end

  it 'does neither, without error, when the peer returns no lines' do
    allow(DRCMM).to receive(:peer_telescope).and_return([])
    expect { trainer.send(:observe) }.not_to raise_error
    expect(trainer).not_to have_received(:check_predict)
  end

  it 'stores the telescope after peering' do
    allow(DRCMM).to receive(:peer_telescope).and_return([])
    allow(DRCMM).to receive(:store_telescope?)
    trainer.send(:observe)
    expect(DRCMM).to have_received(:store_telescope?).with('telescope', {})
  end
end

# analyze, aim and shoot_aimed used to retry by recursion with no cap, all
# inside one tick, so SafetyProcess and a stop request waited until the game reply
# changed. Each example feeds a reply that never changes; the bput stub raises once
# 40 commands go out, so an uncapped retry fails fast instead of hanging the suite.
RSpec.describe 'Retry caps inside one tick' do
  before(:each) { ct_setup }

  # Stubs DRC.bput with replies keyed by command (or :default). An Array gives the replies
  # in order and then repeats its last one. Returns the list of commands sent.
  def record_bput(replies)
    sent = []
    allow(DRC).to receive(:bput) do |command, *_patterns|
      sent << command
      raise "retry never stopped: #{sent.size} commands, last #{command.inspect}" if sent.size >= 40

      reply = replies.fetch(command) { replies.fetch(:default) }
      next reply unless reply.is_a?(Array)

      reply.size > 1 ? reply.shift : reply.first
    end
    sent
  end

  describe TrainerProcess, '#analyze' do
    def build_trainer(analyze_retry_count:)
      trainer = TrainerProcess.allocate
      trainer.instance_variable_set(:@analyze_retry_count, analyze_retry_count)
      trainer.instance_variable_set(:@combat_training_abilities_target, 32)
      allow(trainer).to receive(:waitrt?)
      allow(DRSkill).to receive(:getxp).with('Tactics').and_return(0)
      trainer
    end

    it 'stops after combat_analyze_retry_count retries when nothing can be faced (hidden creatures)' do
      trainer = build_trainer(analyze_retry_count: 3)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => 'Analyze what', 'face next' => 'Face what')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next'] * 4)
      expect(game_state).not_to have_received(:engage)
    end

    it 'engages and stops after combat_analyze_retry_count retries when face next says there is nothing else' do
      trainer = build_trainer(analyze_retry_count: 2)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => 'Analyze what', 'face next' => 'There is nothing else')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next'] * 3)
      expect(game_state).to have_received(:engage).exactly(3).times
    end

    it 'analyzes the new target once face next turns to one' do
      trainer = build_trainer(analyze_retry_count: 3)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => ['Analyze what', 'roundtime'], 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next', 'analyze'])
    end

    it 'analyzes the target face next turns to even with combat_analyze_retry_count 0' do
      trainer = build_trainer(analyze_retry_count: 0)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => ['Analyze what', 'roundtime'], 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next', 'analyze'])
    end

    it 'does not count the first turn to a new target as a failed try' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => ['Analyze what', 'You fail to find any holes'], 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next', 'analyze', 'analyze'])
    end

    it 'counts face-next misses and "no holes" retries against one shared limit' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => ['Analyze what', 'You fail to find any holes'], 'face next' => 'Face what')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next', 'analyze'])
    end

    it 'still stops when every turn lands on a target that answers "Analyze what?"' do
      trainer = build_trainer(analyze_retry_count: 3)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => 'Analyze what', 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      # The first turn is free; every later turn in the same call counts.
      expect(sent).to eq(['analyze', 'face next'] * 5)
    end

    it 'gives only one free turn per call, even when misses come between turns' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => 'Analyze what', 'face next' => ['You turn', 'Face what', 'You turn', 'Face what'])

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next'] * 3)
    end

    it 'counts later turns even when a weakness comes between them (no uncapped turn/weakness cycle)' do
      trainer = build_trainer(analyze_retry_count: 3)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      weakness = 'You reveal a slight weakness'
      sent = record_bput('analyze' => ['Analyze what', weakness] * 20, 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      # The first turn is free; the weakness keeps the count, and each later turn adds one.
      expect(sent).to eq(['analyze', 'face next'] + (['analyze', 'analyze', 'face next'] * 4))
    end

    it 'counts later turns even when a "no holes" miss comes between them' do
      trainer = build_trainer(analyze_retry_count: 3)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      sent = record_bput('analyze' => ['Analyze what', 'You fail to find any holes'] * 20, 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      # Free turn (0), no holes (1), counted turn (2), no holes (3), counted turn (4): stop.
      expect(sent).to eq(['analyze', 'face next', 'analyze', 'analyze', 'face next', 'analyze', 'analyze', 'face next'])
    end

    it 'tells the player once per run when it gives up with nothing to face' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      allow(DRC).to receive(:message)
      record_bput('analyze' => 'Analyze what', 'face next' => 'Face what')

      2.times { trainer.send(:analyze, game_state, 0) }

      expect(DRC).to have_received(:message).with(/\A\*\*\* combat-trainer: analyze: found no target it could analyze after 2 tries/).once
    end

    it 'words the give-up message to fit when every face next turned to a target that answered "Analyze what?"' do
      trainer = build_trainer(analyze_retry_count: 0)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      allow(DRC).to receive(:message)
      sent = record_bput('analyze' => 'Analyze what', 'face next' => 'You turn')

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze', 'face next'] * 2)
      expect(DRC).to have_received(:message).with(/found no target it could analyze/).once
      expect(DRC).not_to have_received(:message).with(/nothing to face/)
    end

    it 'gives up quietly when the last try found no holes' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      allow(DRC).to receive(:message)
      record_bput('analyze' => 'You fail to find any holes')

      trainer.send(:analyze, game_state, 0)

      expect(DRC).not_to have_received(:message)
    end

    it 'keeps a weakness combo going past the retry limit until the massive opening (the intended combo)' do
      trainer = build_trainer(analyze_retry_count: 1)
      game_state = instance_double(GameState, can_engage?: true, engage: nil)
      weakness = 'You reveal a slight weakness'
      sent = record_bput('analyze' => [weakness, weakness, weakness, weakness, 'Your analysis reveals a massive opening'])

      trainer.send(:analyze, game_state, 0)

      expect(sent).to eq(['analyze'] * 5)
    end
  end

  describe AttackProcess, 'aimed retries' do
    def build_attack
      attack = AttackProcess.allocate
      attack.instance_variable_set(:@firing_delay, 0)
      attack.instance_variable_set(:@firing_timer, Time.now)
      attack.instance_variable_set(:@firing_check, 0)
      allow(attack).to receive(:waitrt?)
      allow(attack).to receive(:pause)
      attack
    end

    before(:each) do
      Flags.add('ct-ranged-ammo', 'ammo')
      allow(DRC).to receive(:message)
    end

    describe '#aim' do
      it "gives up after 3 retries a second apart when the game keeps saying you can't move" do
        attack = build_attack
        game_state = instance_double(GameState, 'loaded=': nil)
        sent = record_bput(default: "You don't seem to be able to move to do that")

        attack.send(:aim, game_state)

        expect(sent).to eq(['aim'] * 4)
        expect(attack).to have_received(:pause).with(1).exactly(3).times
        expect(DRC).to have_received(:message).with(/Could not aim after 4 tries/)
      end

      it 'marks the weapon for a reload check on the next tick when it gives up' do
        attack = build_attack
        attack.instance_variable_set(:@firing_check, 2)
        game_state = instance_double(GameState, 'loaded=': nil)
        record_bput(default: "Strangely, you don't feel like fighting right now")

        attack.send(:aim, game_state)

        expect(game_state).to have_received(:loaded=).with(false)
        expect(attack.instance_variable_get(:@firing_check)).to eq(0)
      end

      it 'prints the give-up message once until an aim succeeds' do
        attack = build_attack
        game_state = instance_double(GameState, 'loaded=': nil)
        stuck = "Strangely, you don't feel like fighting right now"
        record_bput('aim' => [stuck, stuck, stuck, stuck, stuck, stuck, stuck, stuck, 'You begin to target', stuck])

        2.times { attack.send(:aim, game_state) }
        expect(DRC).to have_received(:message).with(/Could not aim/).once

        2.times { attack.send(:aim, game_state) }
        expect(DRC).to have_received(:message).with(/Could not aim/).twice
      end

      it 'aims once the status clears within the retries' do
        attack = build_attack
        game_state = instance_double(GameState, 'loaded=': nil)
        sent = record_bput('aim' => ["Strangely, you don't feel like fighting right now", 'You begin to target'])

        attack.send(:aim, game_state)

        expect(sent).to eq(%w[aim aim])
        expect(game_state).to have_received(:loaded=).with(true)
        expect(DRC).not_to have_received(:message)
      end
    end

    describe '#shoot_aimed' do
      it "gives up after 3 retries a second apart when the game keeps saying you don't feel like fighting" do
        attack = build_attack
        game_state = instance_double(GameState, action_taken: nil)
        sent = record_bput(default: "Strangely, you don't feel like fighting right now")

        attack.send(:shoot_aimed, 'shoot', game_state)

        expect(sent).to eq(['shoot'] * 4)
        expect(attack).to have_received(:pause).with(1).exactly(3).times
        expect(DRC).to have_received(:message).with(/Could not shoot after 4 tries/)
        expect(game_state).not_to have_received(:action_taken)
      end

      it 'stops swapping when the weapon keeps reporting it is not in the right hand' do
        attack = build_attack
        game_state = instance_double(GameState, action_taken: nil)
        allow(attack).to receive(:fput).with('swap right').and_return('You swap')
        sent = record_bput(default: 'That weapon must be in your right hand to fire')

        attack.send(:shoot_aimed, 'shoot', game_state)

        expect(sent).to eq(['shoot'] * 4)
        expect(attack).to have_received(:fput).with('swap right').exactly(3).times
      end

      it 'counts the snipe-to-shoot fallback against the same retry budget' do
        attack = build_attack
        game_state = instance_double(GameState, action_taken: nil)
        sent = record_bput('snipe' => 'How can you snipe', 'shoot' => "Strangely, you don't feel like fighting right now")

        attack.send(:shoot_aimed, 'snipe', game_state)

        expect(sent).to eq(%w[snipe shoot shoot shoot])
        expect(DRC).to have_received(:message).with(/\A\*\*\* combat-trainer: Could not shoot after 4 tries/).once
      end

      it 'falls back to a plain shoot once when a snipe is refused' do
        attack = build_attack
        game_state = instance_double(GameState, action_taken: nil)
        sent = record_bput('snipe' => 'How can you snipe', 'shoot' => 'You fire')

        attack.send(:shoot_aimed, 'snipe', game_state)

        expect(sent).to eq(%w[snipe shoot])
        expect(game_state).to have_received(:action_taken).once
      end
    end
  end
end

# GameState#perform_analyze? (the barbarian and plain "analyze <combo>" path)
# retried "You fail to find any" and an "Analyze what?" -> FACE NEXT turn by
# recursion with no cap, let "You must be closer", "You need to hold" and a bput
# timeout ('') fall through to an empty combo reported as success, and threw away
# the combo a successful "no holes" retry had found. Replies below are the game
# line (or its start); the bput stub matches it against the patterns the code sent,
# as DRC.bput does, so a pattern dropped from the code turns its reply into a
# timeout (''). The bput stub raises once 40 commands go out, so an uncapped retry
# fails fast.
RSpec.describe GameState, 'analyze combos' do
  before(:each) { ct_setup }

  # A real combo line; bput returns its 'by landing an? .*' match.
  let(:combo_reply) { 'Armor reduction can be inflicted by landing a punch, a gouge, and a gouge.' }

  # Stubs DRC.bput with game lines keyed by command. An Array gives the lines in
  # order and then repeats its last one. Like DRC.bput, the stub returns the text
  # of the first pattern (a String becomes /pattern/i) that matches the line, or ''
  # (a timeout) when none does. Returns the list of commands sent.
  def record_bput(replies, sent = [])
    allow(DRC).to receive(:bput) do |command, *patterns|
      sent << command
      raise "retry never stopped: #{sent.size} commands, last #{command.inspect}" if sent.size >= 40

      line = replies.fetch(command)
      line = line.size > 1 ? line.shift : line.first if line.is_a?(Array)
      patterns.lazy.map { |pattern| line.match(pattern.is_a?(Regexp) ? pattern : /#{pattern}/i) }.find(&:itself).to_a.first.to_s
    end
    sent
  end

  def build_state(barbarian: false, combo: [])
    gs = GameState.allocate
    gs.instance_variable_set(:@analyze_combo_array, combo)
    gs.instance_variable_set(:@barb_analyzes, { 'accuracy' => 50, 'damage' => 125, 'balance' => 600, 'flame' => 0 })
    gs.instance_variable_set(:@currently_whirlwinding, false)
    allow(gs).to receive(:can_engage?).and_return(true)
    allow(gs).to receive(:waitrt?)
    allow(gs).to receive(:engage)
    allow(DRStats).to receive(:barbarian?).and_return(barbarian)
    allow(DRSkill).to receive(:getrank).with('Expertise').and_return(1000)
    gs
  end

  describe '#perform_analyze?' do
    it 'stops after 3 analyzes and returns false when the game keeps finding no holes' do
      gs = build_state
      sent = record_bput('analyze ' => 'You fail to find any')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '] * 3)
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq([])
    end

    it 'keeps the combo a "no holes" retry found and returns true' do
      gs = build_state
      sent = record_bput('analyze ' => ['You fail to find any', combo_reply])

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '] * 2)
      expect(result).to be true
      expect(gs.analyze_combo_array).to eq(%w[punch gouge gouge])
    end

    it 'keeps a combo found on the third and last analyze' do
      gs = build_state
      sent = record_bput('analyze ' => ['You fail to find any', 'You fail to find any', combo_reply])

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '] * 3)
      expect(result).to be true
      expect(gs.analyze_combo_array).to eq(%w[punch gouge gouge])
    end

    it 'stops after 3 analyzes when every FACE NEXT turns to something that answers "Analyze what?"' do
      gs = build_state
      sent = record_bput('analyze ' => 'Analyze what?', 'face next' => 'You turn')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze ', 'face next'] * 3)
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq([])
    end

    it 'analyzes the target FACE NEXT turns to and keeps its combo' do
      gs = build_state
      sent = record_bput('analyze ' => ['Analyze what?', combo_reply], 'face next' => 'You turn')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze ', 'face next', 'analyze '])
      expect(result).to be true
      expect(gs.analyze_combo_array).to eq(%w[punch gouge gouge])
    end

    it 'returns false without another analyze when FACE NEXT finds nothing else to face' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'Analyze what?', 'face next' => 'There is nothing else')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze ', 'face next'])
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'engages once and returns false, leaving the combo alone, when it must be closer' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'You must be closer')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '])
      expect(gs).to have_received(:engage).once
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'returns false, leaving the combo alone, when it needs to hold a weapon' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'You need to hold')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '])
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'returns false, leaving the combo alone, when bput times out with no recognised reply' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => '')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '])
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'returns false, leaving the combo alone, when the combo reply names no moves it can read' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'by landing a punch, a gouge')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '])
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'returns false, leaving the combo alone, when there is nothing to attack' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'What are you trying to attack?')

      result = gs.send(:perform_analyze?, '', 0)

      expect(sent).to eq(['analyze '])
      expect(result).to be false
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end

    it 'resets the combo ready flag and returns false when the combo cannot repeat yet' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = true
      sent = record_bput('analyze accuracy' => 'cannot repeat')

      result = gs.send(:perform_analyze?, 'accuracy', 50)

      expect(sent).to eq(['analyze accuracy'])
      expect(result).to be false
      expect(Flags['ct-accuracy-ready']).to be_falsey
    end

    it 'sends nothing and returns false when Expertise is below the combo requirement' do
      gs = build_state(barbarian: true)
      Flags['ct-balance-ready'] = true
      allow(DRSkill).to receive(:getrank).with('Expertise').and_return(599)
      sent = record_bput({})

      result = gs.send(:perform_analyze?, 'balance', 600)

      expect(sent).to eq([])
      expect(result).to be false
    end

    it 'analyzes when Expertise is exactly the combo requirement' do
      gs = build_state(barbarian: true)
      Flags['ct-balance-ready'] = true
      allow(DRSkill).to receive(:getrank).with('Expertise').and_return(600)
      sent = record_bput('analyze balance' => combo_reply)

      result = gs.send(:perform_analyze?, 'balance', 600)

      expect(sent).to eq(['analyze balance'])
      expect(result).to be true
    end
  end

  describe '#analyze_for_combo' do
    # Pins each reply pattern the code waits for and the outcome it maps to.
    {
      'a combo line'                               => [nil, :combo, ['analyze ']],
      '"You must be closer"'                       => ['You must be closer', :too_far, ['analyze ']],
      '"You need to hold"'                         => ['You need to hold', :no_weapon, ['analyze ']],
      '"What are you trying to attack?"'           => ['What are you trying to attack?', :no_target, ['analyze ']],
      '"You fail to find any holes" every time'    => ['You fail to find any holes', :no_holes, ['analyze '] * 3],
      '"Analyze what?" with nothing else to face'  => ['Analyze what?', :no_target, ['analyze ', 'face next']],
      'a combo line naming no moves it can read'   => ['by landing a punch, a gouge', :unreadable, ['analyze ']],
      'a line no pattern matches (a bput timeout)' => ['(no pattern matches this line)', :timeout, ['analyze ']]
    }.each do |name, (line, outcome, commands)|
      it "returns #{outcome.inspect} for #{name}" do
        gs = build_state
        sent = record_bput('analyze ' => line || combo_reply, 'face next' => 'There is nothing else')

        expect(gs.send(:analyze_for_combo, '', 0)).to eq(outcome)
        expect(sent).to eq(commands)
      end
    end

    it 'returns :no_target (not :turned) when every FACE NEXT turns to something that answers "Analyze what?"' do
      gs = build_state
      sent = record_bput('analyze ' => 'Analyze what?', 'face next' => 'You turn')

      expect(gs.send(:analyze_for_combo, '', 0)).to eq(:no_target)
      expect(sent).to eq(['analyze ', 'face next'] * 3)
    end

    it 'sends nothing and returns :unavailable when there is nothing to engage' do
      gs = build_state
      allow(gs).to receive(:can_engage?).and_return(false)
      sent = record_bput({})

      expect(gs.send(:analyze_for_combo, '', 0)).to eq(:unavailable)
      expect(sent).to eq([])
    end

    it 'does not analyze again when FACE NEXT turned but nothing is left to engage' do
      gs = build_state
      allow(gs).to receive(:can_engage?).and_return(true, false)
      sent = record_bput('analyze ' => 'Analyze what?', 'face next' => 'You turn')

      expect(gs.send(:analyze_for_combo, '', 0)).to eq(:no_target)
      expect(sent).to eq(['analyze ', 'face next'])
    end

    it 'does not analyze again after "no holes" when nothing is left to engage' do
      gs = build_state
      allow(gs).to receive(:can_engage?).and_return(true, false)
      sent = record_bput('analyze ' => 'You fail to find any holes')

      expect(gs.send(:analyze_for_combo, '', 0)).to eq(:no_target)
      expect(sent).to eq(['analyze '])
    end

    it 'waits for roundtime after each analyze, before acting on the reply' do
      gs = build_state
      log = []
      allow(gs).to receive(:waitrt?) { log << :waitrt }
      record_bput({ 'analyze ' => ['Analyze what?', 'You fail to find any holes', combo_reply], 'face next' => 'You turn' }, log)

      expect(gs.send(:analyze_for_combo, '', 0)).to eq(:combo)
      expect(log).to eq(['analyze ', :waitrt, 'face next', 'analyze ', :waitrt, 'analyze ', :waitrt])
    end
  end

  describe '#update_analyze_array for a non-barbarian' do
    it 'sends one plain analyze and stores its combo' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => combo_reply)

      gs.send(:update_analyze_array)

      expect(sent).to eq(['analyze '])
      expect(gs.analyze_combo_array).to eq(%w[punch gouge gouge])
    end

    it 'sends one plain analyze and nothing else when it finds no combo' do
      gs = build_state(combo: %w[jab])
      sent = record_bput('analyze ' => 'You must be closer')

      gs.send(:update_analyze_array, 'flame')

      expect(sent).to eq(['analyze '])
      expect(gs.analyze_combo_array).to eq(%w[jab])
    end
  end

  describe '#update_analyze_array for a barbarian' do
    it 'does not analyze for the desired combo twice when it cannot repeat yet' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = false
      Flags['ct-damage-ready'] = false
      Flags['ct-balance-ready'] = false
      sent = record_bput('analyze flame' => 'cannot repeat')

      gs.send(:update_analyze_array, 'flame')

      expect(sent).to eq(['analyze flame'])
    end

    it 'tries no other combo when the desired one must be closer (one analyze, one engage)' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = true
      Flags['ct-damage-ready'] = true
      sent = record_bput('analyze flame' => 'You must be closer')

      gs.send(:update_analyze_array, 'flame')

      expect(sent).to eq(['analyze flame'])
      expect(gs).to have_received(:engage).once
    end

    it 'tries no other combo when the desired one times out' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = true
      sent = record_bput('analyze flame' => '')

      gs.send(:update_analyze_array, 'flame')

      expect(sent).to eq(['analyze flame'])
    end

    it 'tries no other combo after 3 "no holes" analyzes' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = true
      Flags['ct-damage-ready'] = true
      sent = record_bput('analyze accuracy' => 'You fail to find any')

      gs.send(:update_analyze_array)

      expect(sent).to eq(['analyze accuracy'] * 3)
    end

    it 'tries no other combo while whirlwinding when the desired one cannot repeat yet' do
      gs = build_state(barbarian: true)
      gs.instance_variable_set(:@currently_whirlwinding, true)
      Flags['ct-accuracy-ready'] = true
      sent = record_bput('analyze accuracy' => 'cannot repeat', 'analyze flame' => combo_reply)

      gs.send(:update_analyze_array, 'accuracy')

      expect(sent).to eq(['analyze accuracy'])
    end

    it 'moves on to the next ready combo when the desired one cannot repeat yet' do
      gs = build_state(barbarian: true)
      Flags['ct-accuracy-ready'] = true
      Flags['ct-damage-ready'] = false
      Flags['ct-balance-ready'] = false
      sent = record_bput('analyze accuracy' => 'cannot repeat', 'analyze flame' => combo_reply)

      gs.send(:update_analyze_array, 'accuracy')

      expect(sent).to eq(['analyze accuracy', 'analyze flame'])
      expect(gs.analyze_combo_array).to eq(%w[punch gouge gouge])
    end
  end

  describe '#parse_analyze_reply' do
    {
      'a three-move combo'                   => ['by landing a punch, a gouge, and a gouge.', %w[punch gouge gouge]],
      'a four-move combo starting with "an"' => ['by landing an elbow, a punch, a gouge, and a punch.', %w[elbow punch gouge punch]],
      'a two-move combo'                     => ['by landing a slam and a jab.', %w[slam jab]],
      'the long "upon the enemy" form'       => ['Balance reduction can be inflicted upon the enemy by landing a swing, a feint, a feint, and a slam.', %w[swing feint feint slam]],
      'a reply that names no combo'          => ['You must be closer', []],
      'a timeout'                            => ['', []],
      'nil'                                  => [nil, []]
    }.each do |name, (reply, moves)|
      it "reads #{name}" do
        expect(GameState.allocate.send(:parse_analyze_reply, reply)).to eq(moves)
      end
    end
  end
end

# ===========================================================================
# What counts as a prepared spell when combat-trainer lets go of its magic
#
# lich-5's XMLData.prepared_spell, which checkprep answers with no argument,
# is the text of the game's <spell> tag: 'None' when nothing is prepared, the
# spell's name otherwise. Both are truthy Strings. The clean-up's clear_magic
# step tested `unless checkprep`, so it never released anything, and the
# before_dying block tested `if XMLData.prepared_spell`, so it sent 'release
# spell' at every exit: 713 of 1,009 such exits in the logs got the game's
# "You aren't preparing a spell." (Alexzander 2026-12-09 10:45:30 UTC).
# ===========================================================================
RSpec.describe 'Releasing magic when combat-trainer finishes' do
  before(:each) { ct_setup }

  # The game's two replies to 'release spell', from the logs.
  let(:released_reply) { "You let your concentration lapse and feel the spell's energies dissipate." }
  let(:nothing_prepared_reply) { "You aren't preparing a spell." }

  # Every command combat-trainer sent with DRC.bput, in order. 'release spell'
  # gets the game's reply for what is prepared.
  let(:sent) { [] }

  before(:each) do
    allow(DRC).to receive(:bput) do |command, *_matches|
      sent << command
      if command == 'release spell'
        XMLData.prepared_spell == 'None' ? nothing_prepared_reply : released_reply
      else
        'Roundtime'
      end
    end
  end

  describe "SpellProcess's clear_magic clean-up step" do
    # A real SpellProcess holding only what the clean-up step reads.
    def spell_process(symbiosis: false)
      process = SpellProcess.allocate
      { settings: OpenStruct.new(cyclic_no_release: []), tk_ammo: nil, regalia_array: nil, symbiosis: symbiosis }
        .each { |name, value| process.instance_variable_set(:"@#{name}", value) }
      process
    end

    # A real GameState at the clean-up's clear_magic step.
    def clear_magic_state
      state = GameState.allocate
      state.instance_variable_set(:@clean_up_step, 'clear_magic')
      state
    end

    it "sends no 'release spell' when the game shows 'None' prepared, but still releases mana" do
      XMLData.prepared_spell = 'None'
      state = clear_magic_state

      expect(spell_process.execute(state)).to be(true)

      expect(sent).to eq(['release mana'])
      expect(state.clean_up_step).to eq('dismiss_pet')
    end

    it 'releases the spell and the mana when the game shows a spell prepared' do
      XMLData.prepared_spell = 'Fire Shards'

      spell_process.execute(clear_magic_state)

      expect(sent).to eq(['release spell', 'release mana'])
    end

    it 'releases a symbiosis too, after the spell and the mana' do
      XMLData.prepared_spell = 'Fire Shards'

      spell_process(symbiosis: true).execute(clear_magic_state)

      expect(sent).to eq(['release spell', 'release mana', 'release symb'])
    end

    it "releases mana and a symbiosis with 'None' prepared, still without 'release spell'" do
      XMLData.prepared_spell = 'None'

      spell_process(symbiosis: true).execute(clear_magic_state)

      expect(sent).to eq(['release mana', 'release symb'])
    end

    it 'releases the cyclic spells first, as before' do
      XMLData.prepared_spell = 'Fire Shards'
      order = []
      allow(DRCA).to receive(:release_cyclics) { order << :cyclics }
      allow(DRC).to receive(:bput) { |command, *_| order << command }

      spell_process.execute(clear_magic_state)

      expect(order).to eq([:cyclics, 'release spell', 'release mana'])
    end

    it 'sends no release at all while the Thief is still unseen after a safety Vanish' do
      XMLData.prepared_spell = 'Fire Shards'
      $invisible = true
      state = clear_magic_state
      state.note_vanish_escape

      expect(spell_process(symbiosis: true).execute(state)).to be(true)

      expect(sent).to be_empty
      expect(state.clean_up_step).to eq('dismiss_pet')
    end

    it 'releases as usual once the Thief is seen again after the Vanish' do
      XMLData.prepared_spell = 'Fire Shards'
      state = clear_magic_state
      state.note_vanish_escape

      spell_process.execute(state)

      expect(sent).to eq(['release spell', 'release mana'])
    end
  end

  describe 'the before_dying block' do
    # Runs the code after GameState (the before_dying block and the entry
    # point) with a CombatTrainer double, then the before_dying block, and
    # returns what it sent with fput.
    def run_teardown(hidden_after_vanish: false)
      fputs = []
      at_exit_blocks = []
      allow(Script).to receive(:at_exit) { |&block| at_exit_blocks << block }
      # Another spec redefines the top-level before_dying as a no-op; hand the
      # block to Script.at_exit as the harness's own does.
      allow(TOPLEVEL_BINDING.receiver).to receive(:before_dying) { |&block| Script.at_exit(&block) }
      allow(TOPLEVEL_BINDING.receiver).to receive(:fput) { |command| fputs << command }
      stub_const('SCRIPT_DIR', File.join(__dir__, 'no-combat-trainer-plugins-here'))
      allow(CombatTrainer).to receive(:new)
        .and_return(double('CombatTrainer', start_combat: nil, mark_finished: nil, hidden_after_vanish?: hidden_after_vanish))
      run_lic_entry('combat-trainer.lic', 'GameState')
      $COMBAT_TRAINER = CombatTrainer.new
      at_exit_blocks.each(&:call)
      fputs
    ensure
      $COMBAT_TRAINER = nil
    end

    it "sends no 'release spell' when the game shows 'None' prepared" do
      XMLData.prepared_spell = 'None'

      expect(run_teardown).not_to include('release spell')
    end

    it "sends 'release spell' when the game shows a spell prepared" do
      XMLData.prepared_spell = 'Fire Shards'

      expect(run_teardown).to include('release spell')
    end

    it "sends no 'release spell' while still unseen after a safety Vanish, even with a spell prepared" do
      XMLData.prepared_spell = 'Fire Shards'

      expect(run_teardown(hidden_after_vanish: true)).not_to include('release spell')
    end
  end
end
