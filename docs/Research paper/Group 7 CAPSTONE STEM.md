# **Comparative Evaluation of Multi-Exit Evacuation Assignment Algorithms Using a Congestion-Aware Agent-Based Pedestrian Simulation**

**Group 7 — STEM Capstone**

**Abstract.** {#abstract} Assigning evacuees to exits is not the same problem as finding a path to an exit. When many agents are sent to the same doorway, queueing and local congestion can make the collectively best assignment different from the individually shortest one. This study developed and evaluated a three-dimensional voxel-based evacuation simulation in the Godot engine to compare multi-exit assignment methods under one pedestrian model, one navigation layer, one objective, and one budget rule. Ten conditions were tested: an unassisted logit baseline, nearest exit, equal split, capacity-aware greedy, congestion-aware greedy, local search, Ant Colony Optimization, Particle Swarm Optimization, static minimum-cost flow, and time-expanded minimum-cost flow. A Social Force movement layer and weighted A* navigation were held constant. The primary experiment used a 150-agent, 30 x 20 m fixture with four exits in a symmetric (S1) and an asymmetric (S2) service-rate scenario, each with ten seeds. The primary outcome was measured total evacuation completion time; secondary outcomes were the individual-time distribution, exit shares, density, queue behaviour, contact-force exposure, computational cost, and the gap between the optimizer's predicted completion time and the simulator's measured outcome. In S1, every one of the nine assignment conditions reduced total time relative to the logit baseline (mean 64.05 s): reductions ranged from 18.61 s (29.1%) to 25.27 s (39.5%), Friedman chi-square(9) = 29.28, p = .00058, Kendall's W = .325, and all nine contrasts survived Holm correction. Time-expanded flow had the lowest mean (38.77 s), but its interval overlapped those of ACO, PSO, local search, and the greedy rules, so the study does not identify a single best optimizer. In S2, with rates of 1.6/1.1/0.7/0.4 persons/s, eight of the nine contrasts survived Holm correction: the capacity-aware and search conditions remained 26.9-32.0% faster than the baseline, while equal split was 43.2% slower and nearest was 22.2% slower (nearest not significant after correction). The best mean changed from time-expanded flow in S1 (38.77 s) to greedy capacity in S2 (52.51 s), so no single optimizer was best in both blocks. The optimizer under-predicted measured completion by 4.39-11.12 s in S1 and 12.87-18.56 s in S2. The 300-agent design did not complete and was replaced by the validated 150-agent design; S3 and S4 were omitted. The study is simulation-only and does not claim real-building validity. Its contribution is a controlled comparison protocol and a paired predicted-versus-measured analysis that shows whether a method that lowers its own estimated cost also improves the simulated evacuation.

**Keywords:** evacuation simulation, multi-exit assignment, agent-based modelling, social force model, congestion-aware optimisation, predicted-versus-measured performance

> **Revision note (project tracking, 28 November 2026).** This is the revised manuscript. Headings carry one of five tags: **[REVISED]** (rewritten against the implemented program), **[EDITED]** (small corrections), **[UNCHANGED]** (retained as written), **[BLUEPRINT]** (a specification of what the section must contain; final prose depends on data that do not exist yet), or **[PROVISIONAL]** (a recommendation that must be confirmed after the experiment). The section-by-section status and the reason for every change are in **Appendix A** and **Appendix B**. Remove the tags and the appendices before submission.

---

# **TABLE OF CONTENTS** {#table-of-contents} [REVISED]

- [Abstract](#abstract)
- [Chapter 1 — Introduction](#chapter-1-introduction)
  - [1.1 Background of the Study](#background-of-the-study)
  - [1.2 Theoretical Background](#theoretical-background)
  - [1.3 Conceptual Framework](#conceptual-framework)
  - [1.4 Scope and Delimitations](#scope-and-delimitations)
  - [1.5 Statement of the Problem](#statement-of-the-problem)
  - [1.6 Objectives of the Study](#objectives-of-the-study)
  - [1.7 Hypotheses](#hypothesis)
  - [1.8 Significance of the Study](#significance-of-the-study)
  - [1.9 Definition of Terms](#definition-of-terms)
- [Chapter 2 — Review of Related Literature and Studies](#chapter-2-review-of-related-literature-and-studies)
- [Chapter 3 — Research Methodology](#chapter-3-research-methodology)
- [Chapter 4 — Results and Discussion](#results-and-discussion)
- [Chapter 5 — Recommendations](#recommendations)
- [References](#references)
- [Appendix A — Revision Status by Section](#appendix-a-revision-status-by-section)
- [Appendix B — Revision Log and Evidence](#appendix-b-revision-log-and-evidence)

---

# **CHAPTER 1 — INTRODUCTION** {#chapter-1-introduction} [REVISED]

### **1.1 Background of the Study** {#background-of-the-study} [EDITED]

Evacuation planning is an important aspect of building and public safety, particularly in environments where large numbers of individuals may need to leave an area within a limited period. During an emergency, the availability of multiple exits does not automatically guarantee an efficient evacuation. When many evacuees are directed toward the same exit or pathway, congestion and queues may develop, potentially increasing the time required for individuals to reach designated safe areas.

Conventional pathfinding algorithms, such as A\* and Dijkstra's algorithm, determine routes based on distance or assigned travel costs. These algorithms are useful for finding paths through an environment. However, selecting the individually nearest or shortest route does not necessarily produce the most efficient evacuation outcome for an entire population. The combined effect of assigning many individuals to the same pathways and exits must also be considered.

Evacuation simulation provides a controlled means of examining these conditions. Agent-based models represent evacuees as individual computational agents whose movement and interactions can produce collective behaviours, including congestion and queuing. These simulations allow different evacuation strategies to be examined under consistent environmental conditions without requiring actual occupants to participate in potentially dangerous experiments.

The assignment problem is difficult for reasons that go beyond route length. Individual decisions interact: every additional agent assigned to an exit changes the queue, the density on the approach, and the travel time of other agents. The effect is non-linear because congestion reduces walking speed and throughput. The objective is collective, so an assignment that is optimal for one agent can be poor for the population. The best assignment also depends on how the crowd model represents movement, so an algorithm's own cost estimate cannot be treated as the outcome. These features make multi-destination assignment a combinatorial problem with emergent, capacity-dependent costs, which is why it must be studied separately from pathfinding.

Previous studies, such as Nirwana et al. (2024) and Yang et al. (2025), explored different approaches to evacuation route optimization and congestion reduction. The Social Force Model (Helbing & Molnár, 1995; Helbing et al., 2000) provides a widely used basis for simulating pedestrian movement and interactions during evacuation.

Existing work has examined evacuation routing, exit choice, and congestion-aware optimization, but the studies reviewed in Chapter 2 do not report a controlled comparison of several multi-exit assignment methods under the same pedestrian model, navigation layer, objective, and budget rule with both predicted and measured outcomes. This study addresses that narrower gap.

This study uses a three-dimensional voxel-based agent simulation developed in the Godot game engine to compare **multi-exit assignment** methods under a common pedestrian-level simulation. The comparison includes an unassisted logit control, two simple assignment controls (nearest exit and equal split), two greedy heuristics (capacity-aware and congestion-aware), local search, two metaheuristics (Ant Colony Optimization and Particle Swarm Optimization), and two network-flow models (static minimum-cost flow and time-expanded minimum-cost flow). A\* and flow-field navigation are **not** treated as assignment algorithms; they are held constant as the navigation layer that carries agents to whichever exit the assignment method chooses.

The study measures evacuation completion time, individual evacuation time, exit distribution, local density, queue behaviour, contact-force exposure, and computational cost. It also compares the optimizer's **predicted** completion time with the simulator's **measured** completion time. The latter is a distinct contribution: an assignment method can lower its own predicted cost while making the measured evacuation worse, so prediction error must be reported rather than assumed away.

### **1.2 Theoretical Background** {#theoretical-background} [REVISED]

This study is grounded in agent-based modelling, pedestrian dynamics, multi-destination assignment, congestion-aware optimization, network-flow theory, and queueing. The sections below explain the concepts that justify the research design. The implemented equations, constants, and numerical rules are specified in **Section 3.13**; this chapter keeps the theoretical argument, and the methodology keeps the auditable specification.

| Function | Question answered | Implementation in this study |
|---|---|---|
| **Exit assignment** | Which exit should each agent or group use? | The optimizer: baselines, greedy heuristics, local search, ACO, PSO, and two flow models |
| **Pathfinding / navigation** | How does an agent travel to the assigned exit? | Weighted A\* over the voxel navigation graph; optional shared per-exit flow fields |
| **Pedestrian movement** | How does the agent physically move and interact? | Reciprocal Social Force Model, kinematic ground-probe locomotion, exit admission policy |

A\* is part of the experimental **apparatus**, not a competing assignment method. Conflating the three functions would make the comparison meaningless.

#### **Agent-Based Modelling**

Agent-based modelling represents a system through individual entities that follow defined behavioural rules and interact with other agents and their environment. In this simulation, each agent represents an evacuee with an individual desired walking speed, a sampled pre-movement delay, a body radius and mass, a per-exit familiarity value, and a behavioural state (pre-movement, idle, wandering, seeking an exit, queued, arrived, evacuated, or dead). Interactions among agents produce collective phenomena such as lane formation, arching at exits, congestion, and queuing. The approach is appropriate because the research question is about how individual destinations produce a collective outcome, not about the behaviour of a single shortest path.

#### **Pedestrian Dynamics and the Social Force Model**

The simulator represents local movement with the Social Force Model of Helbing and Molnár (1995) and Helbing, Farkas, and Vicsek (2000). Conceptually, each agent has a desired velocity toward its current waypoint and is acted on by four forces: a psychological repulsion from other pedestrians, a body-contact force when bodies overlap, a sliding-friction force, and a repulsion from walls. The psychological force is anisotropic: an agent is affected less by people behind it than by people in front, which allows lanes and directional flow to emerge. The contact force is a soft force, not a hard collision, and the default locomotion is a kinematic ground probe rather than engine collision.

Two behavioural inputs matter for the comparison. First, free walking speed is sampled from a truncated normal distribution based on Weidmann's (1993) empirical mean and spread. Second, pre-movement delay is sampled from a lognormal distribution, so agents do not start at the same time. Both are held constant across assignment conditions.

The model is a **movement layer**, not a validated representation of a specific building. It does not model panic, group cohesion, leadership, smoke visibility, or injury. The study therefore does not claim that the simulated crowd is behaviourally realistic; it claims that the same crowd model is used for every assignment condition. The equations, parameters, and numerical scheme are in **Section 3.13.1–3.13.2**.

#### **Pathfinding and Navigation**

A\* (Hart et al., 1968), Dijkstra's algorithm (Dijkstra, 1959), and breadth-first search are established graph-search methods. A\* uses a heuristic estimate of the remaining cost; Dijkstra's algorithm expands by accumulated cost; breadth-first search is appropriate for unweighted graphs. In evacuation simulation, these methods determine how an agent travels to a destination, not which destination it should use.

The simulator builds a weighted graph over the voxel grid. The graph allows straight, diagonal, and one-block stair moves, and it penalises walls, exposed gaps, stairs, and slabs differently. The navigation layer returns the cheapest route for the current weights. One shared flow field per exit can be baked when flow fields are enabled; the current test scene disables them, so agents use A\* paths. In either mode, there is one cheapest route per (agent, exit) pair, and the optimizer cannot choose between parallel corridors to the same exit. A reactive congestion heat, built from agents' stuck reports, can raise path costs; it is a memory of recent difficulty, not a prediction of a proposed assignment. The navigation setting is held constant across conditions. Details are in **Section 3.13.3**.

#### **Multi-Exit Assignment and Combinatorial Optimization**

Multi-exit assignment is the problem of distributing a population among exits so that the collective evacuation is efficient. It is not a pathfinding problem. Individual decisions interact through shared corridors and exits: assigning one more agent to an exit changes the queue, the density on the approach, and the travel time of other agents. The objective is therefore collective, and the best assignment for one agent may be poor for the population.

With *N* agents and *E* exits, per-agent enumeration has *E<sup>N</sup>* possibilities (4<sup>150</sup> in the primary scenario). The implementation groups agents into spatial cohorts and searches over cohort-to-exit vectors, expanding to agents only when assignments are applied. The cohort count is capped, and the search space is therefore much smaller than the per-agent space.

The implemented methods fall into five families:

| Family | Methods in this study | Role |
|---|---|---|
| Behavioural control | Unassisted logit exit choice | The system's default behaviour; optimizer off |
| Simple assignment controls | Nearest exit; equal split | Show whether global assignment adds anything beyond distance or even counts |
| Greedy heuristics | Capacity-aware greedy; congestion-aware greedy | Fast, deterministic, interpretable baselines |
| Search methods | Local search (single moves + pair swaps); ACO; PSO | Improve on greedy seeds; ACO and PSO are hybrids seeded by local search/greedy congestion, and ACO adds a final polish |
| Network optimization | Static minimum-cost flow; time-expanded minimum-cost flow | Expose the assignment as a capacity/time flow problem; both are relaxations rounded to one exit per cohort |

Exhaustive search is an **exact reference**, not a main condition: it is feasible only for small cohort counts and is used to verify that the heuristic results are not better than exact. "Flow assignment" in the codebase is a shared rounding/initialisation helper for the two flow models, not a separate selectable method.

The optimizer scores an assignment with a weighted sum of predicted makespan, predicted corridor congestion delay per agent, and predicted exit waiting per agent. Only those three terms are implemented; contact-force, route-switching, and hazard terms are not. A lower score means a better **predicted** assignment under the model, not a better evacuation. The distinction between predicted cost and measured outcome is central to this study. The objective, weights, and normalisation are in **Section 3.13.4**.

Network-flow formulations treat assignment as a capacity-constrained transportation problem, while queueing theory treats exit service as a server that admits arrivals at a finite rate. The implemented static and time-expanded flow models represent the first; the deterministic FIFO model represents the second. Both are relaxations or approximations of the pedestrian process, not measurements of it.

#### **Congestion, Capacity, and Queueing**

Congestion occurs when the number of pedestrians attempting to use a pathway or exit exceeds the movement or admission rate represented by the simulation. In this simulator, local density is measured from same-floor neighbours within a fixed radius. This is a local crowding probe, not a spatial average or a door-specific density.

The optimizer uses a deterministic demand-to-capacity predictor over the cells a candidate route crosses. It estimates a lane width from the navigation field, converts cohort demand into a peak flow, compares it with a modelled capacity, and converts the excess into agent-seconds. The predictor is a ranking model, not a measurement. The simulator separately records the actual local density, so predicted and measured congestion can be compared.

Exit admission is a policy model, not door geometry. Each exit is a trigger volume; with a configured service rate, arrivals enter a first-in, first-out queue and are admitted at a fixed interval. A rate of zero means unlimited admission, in which case the optimizer's queue term is zero by definition. A queue limit can reject over-limit arrivals, but the optimizer treats it as a steep penalty rather than a hard constraint. Receiving capacity binds only when evacuated agents are retained. These semantics are why the experiment must configure finite service rates: otherwise it cannot test queue-aware assignment. The formulas and policy details are in **Section 3.13.5–3.13.6**.

#### **Summary of the Implemented Model**

- A reciprocal Social Force Model at 30 Hz, with kinematic locomotion and a seeded per-agent random stream.
- A lognormal pre-movement delay and a logit baseline for exit choice when the optimizer is off.
- Weighted A\* navigation, with optional shared flow fields; no alternative-route enumeration.
- Cohort-to-exit assignment with three predicted cost terms: makespan, congestion delay, and queue waiting.
- Ten experimental conditions: one behavioural baseline and nine experimental assignment conditions.
- Measured outcomes recorded independently of the optimizer's prediction.
- No hazard, route-level, or injury claims.

### **1.3 Conceptual Framework** {#conceptual-framework} [REVISED]

This study is guided by an Input–Process–Output–Feedback (IPO-F) model rather than a one-way IPO model, because the implemented system can re-solve during a run.

![Conceptual framework](conceptualframework_ipo_f.png)

**Figure 1.** Input–Process–Output–Feedback framework for the comparative evaluation of multi-exit assignment methods. The diagram shows the ten conditions (C0–C9), the 150-agent S1/S2 single-solve design, the omitted scale/disruption studies, and the predicted-versus-measured output. It was generated from `tools/make_figure1.py`.

| Component | Contents |
|---|---|
| **Input** | A fixed 30 × 20 m voxel fixture with four exits and spawn cells (the scale replication was dropped); 150 agents in the primary scenarios; 1.0 m spawn clearance; desired-speed and pre-movement distributions (6.0 s mean); exit admission rates; navigation graph and flow fields; assignment method and objective weights; cohort size and search budget; solve policy; fixed random seed |
| **Process** | Build spatial cohorts → bake one cost field per exit → evaluate candidate cohort-to-exit assignments with the common objective → validate and apply assignments → simulate Social Force movement and exit admission → re-solve on the configured policy or disruption → record snapshots and events |
| **Output** | Measured evacuation time (total, average, median, P95, maximum), exit distribution, local density, queue behaviour, contact-force exposure, route changes, computational time, and the gap between predicted and measured completion time |
| **Feedback** | Single-solve for S1/S2; assignment persistence, a 4 m commitment radius, a 2 s minimum gap between solves, and a 10% hysteresis guard (the gap and hysteresis are inactive after the single solve) |

The framework supports two comparisons. The **primary** comparison holds the environment fixed and compares assignment methods. The secondary scale and disruption comparisons were dropped after the 300-agent density pilot; only the primary S1/S2 comparison is reported.

The framework also separates the research variables from the software workflow:

- **Independent variable:** the assignment condition (ten levels: the unassisted logit baseline and nine experimental assignment conditions).
- **Controlled variables:** the map, exits and service rates, agent population, spawn clearance, desired-speed and pre-movement distributions, navigation layer, objective weights, cohort size and cap, search budget, solve policy (including hysteresis and first-solve delay), and seed.
- **Dependent variables:** total evacuation completion time (primary), average/median/P95/maximum individual time, exit distribution, local density, queue behaviour, contact-force exposure, route changes, solver and pipeline time, and predicted-versus-measured error.
- **Feedback:** periodic or triggered re-solve under the configured policy.

A fixed environment and a fixed assignment are not the same thing. A run can have a fixed map and still re-solve as congestion changes; conversely, the primary scenarios here disable re-solving so that the comparison isolates the assignment method. The secondary disruption experiment changes the environment and enables re-solving. This distinction is stated again in Chapter 3.

### **1.4 Scope and Delimitations** {#scope-and-delimitations} [REVISED]

#### **Scope**

This study develops and evaluates a 3D voxel-based evacuation simulation in the Godot engine (Godot Engine, 2026) to compare multi-exit **assignment** methods under a common pedestrian-level simulation. The primary comparison holds the environment fixed and includes the following conditions:

1. unassisted logit exit choice (optimizer off);
2. nearest exit;
3. equal split;
4. capacity-aware greedy;
5. congestion-aware greedy;
6. local search;
7. Ant Colony Optimization (ACO);
8. Particle Swarm Optimization (PSO);
9. static minimum-cost network flow; and
10. time-expanded minimum-cost network flow.

Exhaustive search is used only as an exact reference on small synthetic instances. A\*, flow-field navigation, and the Social Force Model are held constant and are not experimental conditions.

The study evaluates the conditions on total evacuation completion time (primary outcome), average and distributional individual evacuation time, exit distribution, local density, exit queue length and waiting time, contact-force exposure, route changes, and computational execution time. It also evaluates the agreement between the optimizer's predicted completion time and the measured completion time.

The primary experiment consists of two fixed-environment scenarios (S1 symmetric and S2 asymmetric), each with 150 agents, four exits, and explicitly configured finite service rates. The primary fixtures are 30 × 20 m and use 1.0 m spawn clearance (approximately two body diameters), giving an initial density of 0.25 persons/m². S1/S2 use a **single solve** policy: the first accepted assignment is retained for the whole run, and queue, spawn, environment, and periodic re-solve triggers are disabled. S3 (scale) and S4 (disruption) were dropped after the 300-agent pilot failed to complete; they are reported as omitted, not as null results. The 150-agent primary design completes the S1 fixture in about 57 s of simulation. All runs use the balanced objective preset, 4 m cohorts, a maximum of 60 cohorts, the same navigation and crowd parameters, the same 6.0 s pre-movement mean, and the same 2000 ms budget for the budgeted search methods. Because the primary scenarios use finite rates, the queue term is active; a zero rate would make queue-aware claims invalid.

#### **Delimitations**

The study is limited to computer-based simulation. It does not involve real evacuation drills, real building occupants, or empirically calibrated crowd data. Panic, queuing culture, group cohesion, leadership, wayfinding uncertainty, smoke visibility, fire spread, structural damage, and injury are not part of the experiment. The simulator contains separate gas/smoke/heat and water systems, but they are not coupled to the optimizer's cost model and are not recorded as hazard exposures in this study; they are therefore outside its scope.

The optimizer chooses **exits, not corridors**. It cannot split a cohort across parallel corridors to the same exit, because the navigation layer provides one cheapest path per (agent, exit) pair. Authored waypoint routes and route-level optimization are outside the scope.

Exit throughput is a modelled single-server admission rate, not a measured door. Receiving capacity is a policy limit on retained agents, not a geometric area. Contact force is a soft-body simulation diagnostic in newtons, not a validated injury metric. The study therefore compares **relative simulated performance**; it does not claim real-world predictive accuracy or operational recommendations for actual buildings.

The study is also limited by its conditions: one simulator, one implementation of each algorithm, one objective preset in the primary comparison, and a finite number of seeds. The findings are conditional on these choices.

### **1.5 Statement of the Problem** {#statement-of-the-problem} [REVISED]

This study aims to determine the differences in simulated evacuation performance among conventional and optimization-based multi-exit assignment methods using a congestion-aware agent-based pedestrian simulation. Specifically, it seeks to answer the following questions:

1. **Primary.** Is there a significant difference in total evacuation completion time among the tested multi-exit assignment conditions?
2. How do the conditions compare in average individual evacuation time, its distribution (median, P95, maximum), and the distribution of evacuees among available exits (accepted counts and shares, and assigned counts)?
3. What differences can be observed in congestion-related measurements (peak and time-weighted mean local density), exit queue behaviour (current and peak queue length, average and maximum waiting time, utilization), and contact-force exposure (peak force, loaded P99, agent-seconds above 2 kN and 3 kN) among the conditions?
4. How do the conditions compare in computational execution time (solver time per solve and cumulative pipeline time), and how stable are their evacuation outcomes across repeated seeds (across-seed coefficient of variation and same-seed repeatability, defined in Section 3.12)?
5. **Exploratory.** How closely does each method's predicted completion time agree with the measured completion time, and does the prediction error differ systematically among methods?

### **1.6 Objectives of the Study** {#objectives-of-the-study} [REVISED]

The general objective of this study is to comparatively evaluate multi-exit evacuation assignment methods using a congestion-aware agent-based pedestrian simulation.

Specifically, the study aims to:

1. Measure and compare the total evacuation completion time produced by each assignment condition.
2. Determine and compare average individual evacuation time, its distribution, and the distribution of evacuees among available exits.
3. Examine differences in peak and time-weighted mean local density, exit queue behaviour, and contact-force exposure during simulated evacuations.
4. Evaluate solver and pipeline computational time and determine the stability of evacuation outcomes across repeated seeds using the statistics defined in Section 3.12.
5. Quantify the agreement between predicted and measured completion times for each method and identify systematic over- or under-prediction.

### **1.7 Hypotheses** {#hypothesis} [REVISED]

The primary outcome is total evacuation completion time. The null and alternative hypotheses are:

**H₀:** There is no statistically significant difference in total evacuation completion time among the tested multi-exit assignment conditions under the specified simulation conditions.

**H₁:** At least one tested multi-exit assignment condition produces a statistically significant difference in total evacuation completion time compared with at least one other condition under the specified simulation conditions.

Secondary outcomes (average time, density, queue behaviour, contact exposure, computational time, and prediction error) are analysed as **exploratory comparisons**. They are reported with effect sizes and multiplicity control, but they are not framed as confirmatory tests. This prevents the study from claiming significance for whichever secondary metric happens to separate by chance.

The unit of analysis, the repeated-measures structure, the primary test, the post-hoc procedure, the multiplicity adjustment, the effect-size measures, and the handling of incomplete runs are specified in **Section 3.12**. Ten seeds per condition is a resource-constrained design choice, not a power calculation; the study reports uncertainty, treats non-significant differences as inconclusive rather than as evidence of equivalence, and does not claim more precision than the data support.

### **1.8 Significance of the Study** {#significance-of-the-study} [REVISED]

This study examines how different multi-exit assignment methods influence simulated evacuation performance within a common agent-based simulation. It may provide information about the relationship between exit assignment, pedestrian congestion, evacuation time, and computational cost, without claiming real-world predictive validity.

**1. Students and Future Researchers.** The study may serve as a reference for students and researchers interested in evacuation simulation, pedestrian dynamics, multi-destination assignment, and computational modelling. It documents a reproducible comparison protocol and a measurement vocabulary that later studies can reuse.

**2. Educators and Academic Institutions.** The simulation may serve as an educational resource for demonstrating the application of mathematical, computational, and engineering concepts to evacuation-related problems, including the difference between pathfinding and assignment.

**3. Software Developers and Simulation Researchers.** The findings may clarify the performance trade-offs among greedy heuristics, local search, metaheuristics, and network-flow relaxations when applied to the same assignment problem, under a common objective and a defined budget rule, with the same simulator. The study also documents where the optimizer's prediction diverges from the simulation's measurement.

**4. Building Administrators and Emergency Planning Researchers.** The study may provide preliminary, simulation-only insights into how exit-assignment strategies affect modelled evacuation. The findings must not be interpreted as direct operational recommendations for real buildings without calibration and real-world validation.

**5. The Community.** The study may promote awareness of evacuation planning and of the effects of crowd congestion during emergencies.

### **1.9 Definition of Terms** {#definition-of-terms} [REVISED]

The following terms are used operationally in this study.

- **Assignment condition.** One of the ten experimental levels (C0–C9): the unassisted logit baseline or one of nine optimizer conditions.
- **Cohort.** A group of agents sharing a spatial bucket (4 m edge) whose agents are assigned to the same exit. Cohorts reduce the per-agent search space; the assignment is applied to individual agents.
- **Exit assignment.** The decision of which exit each agent or cohort should use. It is distinct from pathfinding, which decides how the agent travels to that exit.
- **Pathfinding / navigation.** The weighted A* search over the voxel navigation graph that produces a route from an agent's position to an assigned exit.
- **Predicted completion time.** The optimizer's model-based estimate of the remaining time to evacuate the accepted assignment. It is not a measurement.
- **Measured completion time.** The last recorded admission minus the run start, from the simulator's event record. It is the primary outcome.
- **Prediction error.** The aligned difference between the measured outcome and the prediction. This study reports both the from-start error and the remaining-time error; the sign convention is stated in Section 3.11.
- **Finite service rate.** A modelled exit-admission policy in persons per second. A rate of zero means unlimited admission and makes the queue term zero by definition.
- **Local density.** The number of same-floor agents within 1.4 m of an agent, including the agent itself, divided by the probe area π(1.4)².
- **Contact-force exposure.** The integral of soft-body contact force above a threshold, in agent-seconds. It is a simulation diagnostic, not an injury measure.
- **Run.** One simulation of one scenario, condition, seed, and repeat index. One run is one observation.
- **Same-seed repeat.** A second run of the same cell with the same seed, used to estimate scheduling variance rather than seed variance.
- **Stable (descriptive).** A condition whose across-seed coefficient of variation is below 10% and whose runs are complete. This is a descriptive convention, not a significance test.

---

# **CHAPTER 2 — REVIEW OF RELATED LITERATURE AND STUDIES** {#chapter-2-review-of-related-literature-and-studies} [REVISED]

This chapter reviews literature on evacuation simulation, pedestrian dynamics, pathfinding, multi-exit assignment, congestion and exit capacity, and validation. It is organised thematically and critically: each section states what the reviewed work establishes, what it does not establish, and why that matters for the present study. The chapter ends with a comparison matrix and a scoped gap statement.

The review is **purposive, not systematic**. It covers the sources cited here and does not claim to exhaust the field. The gap statement in Section 2.8 is therefore limited to the studies reviewed.

### **2.1 Evacuation Simulation Tools and Their Validation**

Smažinka et al. (2026) reviewed evacuation simulation tools and examined platforms such as Pathfinder, MassMotion, LEGION, buildingEXODUS, and FDS+Evac. The tools differ in modelling approach, behavioural representation, visualisation, and integration capability. The review identified persistent challenges in behavioural realism, empirical validation, standardisation, and interoperability. Its most important implication for the present study is that simulation tools are not interchangeable: results depend on the model, not only on the algorithm being tested.

Cuesta et al. (2017) compared the configuration and validation of egress modelling tools using school evacuation data collected through observations and video recordings between 2011 and 2014. The data included pre-movement times, routes, walking speeds, and arrival times. The compared tools produced different results even under similar initial conditions. This supports two design decisions in the present study: a single simulator must be used for all algorithm conditions, and measured outcomes must be reported separately from optimizer predictions.

Zheng, Zhong, and Liu (2009) compared seven methodological approaches to building evacuation modelling, and Duives, Daamen, and Hoogendoorn (2013) reviewed the state of the art in crowd motion simulation. Both reviews show that model choice changes the phenomena a simulator can represent: cellular models emphasise local occupancy, continuous models emphasise interaction forces, and network models emphasise route and capacity. None of these reviews establishes that one model is universally valid. The present study therefore treats the simulator as a controlled experimental apparatus, not as a validated replica of a specific building.

These studies also make an important distinction that the present study adopts. **Validation** asks whether a simulator reproduces observed behaviour. **Comparison** asks whether one decision rule performs better than another under the same simulator. This study addresses the second question. Using one simulator improves internal consistency, but it does not establish empirical accuracy.

### **2.2 Agent-Based Modelling and Pedestrian Dynamics**

Agent-based modelling represents each evacuee as an individual entity with characteristics and behavioural rules. Smažinka et al. (2026) note that agent-based models can represent individual differences and interactions that aggregate models cannot. Senanayake, Kieu, Zou, and Dirks (2024) provide a systematic review of agent-based pedestrian evacuation simulation, which is a useful entry point to the model families used here. When many agents independently choose the same corridor or exit, congestion can emerge without any central instruction. This is directly relevant to the present study, where the assignment method changes individual destinations and the crowd model produces the collective consequences.

The Social Force Model (Helbing & Molnár, 1995) describes pedestrian movement through a desired-motion term and interaction forces from other pedestrians and boundaries. Helbing, Farkas, and Vicsek (2000) extended the analysis to escape panic and showed how individual interactions can produce collective crowd phenomena, including arching and clogging at exits. Helbing, Buzna, Johansson, and Werner (2005) combined experiments, simulations, and design solutions for self-organised crowd dynamics. Helbing, Johansson, and Al-Abideen (2007) analysed crowd disasters empirically and showed how density, pressure, and local interactions combine at bottlenecks. Weidmann (1993) provides the empirical basis for the free walking-speed distribution used here. Moussaïd, Helbing, and Theraulaz (2011) discuss how simple local rules can produce lane formation and crowd disasters.

The Social Force Model has known limitations. It is a continuous force model with parameters that are often transferred from a small number of experiments; it does not represent group cohesion, leadership, wayfinding knowledge, or smoke visibility; and its contact force is not a validated injury measure. Haghani and Sarvi (2016) show that exit choice in normal egress and emergency evacuation differs in ways that a simple distance-and-density rule does not capture. Lovreglio, Borri, dell'Olio, and Ibeas (2014) model exit choice with a random-utility discrete-choice formulation, which is the same family as the logit baseline used here. This is why the present study treats the crowd model as a fixed movement layer and the logit exit choice as a behavioural baseline, not as a validated model of a specific population.

The model is appropriate for this study for a narrower reason: it produces local interactions, congestion, and queuing, and it can be held constant while the assignment layer changes. The study does not test whether the Social Force Model is behaviourally realistic. It tests whether assignment methods differ under the same movement model.

### **2.3 Pathfinding and Navigation**

A\* (Hart et al., 1968), Dijkstra's algorithm (Dijkstra, 1959), and breadth-first search are established graph-search methods. A\* uses a heuristic estimate of the remaining cost; Dijkstra's algorithm expands by accumulated cost; breadth-first search is appropriate for unweighted graphs. In evacuation simulation, these methods determine how an agent travels to a destination.

The crucial distinction for this study is that pathfinding does not decide **which** destination an agent should use. A shortest path to an overloaded exit can be individually rational and collectively poor. Nirwana et al. (2024) make a related distinction at the graph level: they formulate evacuation as a multi-vertex, multi-goal problem and use Ant Colony Optimization to search across multiple origins and destinations, rather than solving a single shortest path.

Pathfinding also differs from assignment in its treatment of cost. A route planner can respond to static weights or to dynamic congestion, but it still returns a path for a given destination. Assignment changes the destination itself, which changes the demand on every shared corridor and exit. This is why an assignment method can improve or worsen congestion even when every agent follows its own shortest path.

The present simulator uses weighted A\* over a voxel navigation graph and supports one shared flow field per exit. The current test scene disables flow fields and therefore uses A\* paths; the experiment holds that setting constant. In either mode, the optimizer cannot choose among parallel corridors to the same exit. This is a deliberate scope limit, and it is stated rather than hidden.

### **2.4 Multi-Exit Assignment in Buildings**

A body of work has addressed exit selection and evacuation assignment at the building level. Abdelghany, Abdelghany, Mahmassani, and Alhalabi (2014) proposed an optimisation framework for evacuating large crowded pedestrian facilities. Song, Sun, Xie, Li, Wang, and Han (2018) improved the Social Force Model with a characteristic-time term and proposed an exit-assignment strategy for pedestrian evacuation. Hao, Zhang, Shao, and Xing (2014) studied exit-selection strategies in multi-exit pedestrian simulations. Fu, Shi, Zeng, Zhang, Liu, and Liu (2021) examined pedestrian evacuation optimisation in a multi-exit building, and Wu, Wang, Jiang, Wang, and Zhou (2021) optimised a multi-exit subway station through overall partition and local railing design.

Other studies address adjacent decisions. Kurdi, Al-Megren, Althunyan, and Almulifi (2018) examined how exit placement affects evacuation plans, which is a layout decision rather than an assignment rule. Guo (2018) formulated potential-based dynamic pedestrian flow assignment, and Zhang and Jia (2020) proposed an optimal guidance strategy for crowd evacuation with multiple exits using hybrid multiscale modelling. These studies establish that multi-exit assignment and guidance are active research problems, and that the decision variable can be an exit, a route, a sign, a guide, or a physical partition.

Comparative studies also exist. Chen and Zhan (2008) used agent-based modelling to compare simultaneous and staged urban evacuation strategies, and Koo, Kim, Kim, and Christensen (2013) compared high-rise evacuation strategies for people with disabilities. These studies compare strategies at the urban or building-strategy level; they do not compare assignment-algorithm families inside one pedestrian simulator with a common objective.

The studies differ in what they hold constant and what they measure. Some evaluate a proposed assignment rule inside a pedestrian model; others optimise a network or a layout; others study guidance or signage. Their reported outcomes are often evacuation time, flow rate, or route cost. The studies reviewed here do not report a controlled comparison of several assignment-algorithm families inside the same pedestrian-level simulator, with the same navigation layer, objective, and defined budget rule, and with both predicted and measured outcomes. That combination is the space the present study investigates; it is not a claim that no related study exists.

Three limitations recur across this group. First, the decision variable is often a route, a sign, or a layout rather than the exit assignment itself. Second, evaluation is often a single strategy or a single model, without a common objective across competing methods. Third, the optimizer's predicted cost is rarely paired with the measured pedestrian outcome. These limitations motivate the present comparison.

### **2.5 Assignment Algorithms and Optimisation**

Vermuyten, Beliën, De Boeck, Reniers, and Wauters (2016) reviewed optimisation models for pedestrian evacuation and design problems and showed that the literature spans different decision problems and solution methods, with different objective functions. This supports the present study's decision to compare method families rather than declare one family superior.

Nirwana et al. (2024) combined a multi-vertex, multi-goal formulation with ACO and compared ACO with Dijkstra's algorithm and breadth-first search on evacuation route problems with multiple starting points and destinations. They reported that ACO achieved the lowest evacuation time and highest efficiency among the compared algorithms in their experiments. The study demonstrates that optimisation can improve multi-origin, multi-destination routing. Its reported evaluation, however, is at the graph/route level rather than a pedestrian-level crowd simulation with density and contact measurements.

Yang et al. (2025) developed an emergency evacuation route optimisation model for flood disasters by coupling a hydrodynamic model with intelligent optimisation and a road-congestion model. Their work shows that congestion-aware routing is not novel in itself. What remains open is how different assignment methods behave inside a pedestrian-level simulation, where congestion is an emergent consequence of movement rather than a road-link cost.

Ishida and Miki (2026) developed a geographic evacuation route optimisation method for natural disasters. Their system uses geographic information, geocoding, disaster- and flood-risk mapping, road-network analysis, and route calculation toward shelters, and evaluates usability with the System Usability Scale. It addresses route planning at the geographic scale, not multi-exit assignment inside a building. It is relevant because it shows how environmental risk can be incorporated into routing, which is a natural extension of the present work but not part of its experiment.

ACO (Dorigo & Gambardella, 1997) and PSO (Kennedy & Eberhart, 1995) are established metaheuristics for combinatorial search. Minimum-cost flow is a classical network optimisation problem (Ahuja et al., 1993); the time-expanded form is the quickest transshipment problem (Hoppe & Tardos, 2000). Local search is a standard stochastic local-search family (Hoos & Stützle, 2004). The present study includes these families not to claim that one family is universally superior, but to compare them under a common objective and simulator, with a common wall-clock limit for the budgeted search methods and reported effort for every condition.

Two methodological points follow from the literature. First, the implemented ACO and PSO are **hybrids**: both are seeded by a local search that starts from the congestion-aware greedy assignment, and ACO also runs a final polish while PSO's global best starts at the seed. The study therefore compares implemented hybrid configurations, not pure textbook ACO or PSO. Seed cost and final cost must be reported separately. Second, a network-flow model is a **relaxation**: it may split a cohort between exits, and the result must be rounded to a feasible one-exit assignment. The rounding rule, the split count, and the kept-seed decision must be reported.

### **2.6 Congestion, Exit Capacity, and Queueing**

Congestion in crowd simulation is an emergent property of local interactions and exit capacity. Helbing et al. (2000) show how clogging and arching can appear at bottlenecks even when individuals are trying to move efficiently. Hoogendoorn and Daamen (2005) studied pedestrian behaviour at bottlenecks and showed that capacity and walking behaviour depend on the geometry and the composition of the crowd. Kretz, Grünebohm, and Schreckenberg (2006) measured flow through a controlled bottleneck and characterised the transition between free flow and congested flow. Seyfried, Steffen, Klingsch, and Boltes (2005) revisited the pedestrian fundamental diagram, Seyfried et al. (2009) extended the bottleneck analysis, and Vanumu, Rao, and Tiwari (2017) reviewed fundamental diagrams across studies. Together they establish the density–speed–flow relationship that makes crowding a non-linear constraint rather than a simple count.

This literature explains why balancing the **number** of people across exits does not necessarily balance evacuation performance. Two exits with equal counts can have different approach widths, queue disciplines, and walking speeds. A capacity-constrained assignment must consider flow, not only counts. Queueing theory supplies the service-server view used for exit admission (Kendall, 1953). Daamen and Hoogendoorn (2012) further show that emergency door capacity depends on door width, population composition, and stress level, which is why the present study treats exit service rates as modelled constraints rather than as measured door geometry.

In the present simulator, congestion is measured as local density (agents within 1.4 m on the same floor), and exit capacity is modelled as a single-server admission rate. These are different constructs from road-link congestion and from a fundamental-diagram measurement. The optimizer's congestion term is a demand-to-capacity prediction over candidate routes, and its queue term is a deterministic FIFO model. Neither is a measurement. The study therefore reports predicted and measured congestion separately.

A second issue is that default exits have no configured service rate. When the rate is zero, admission is unlimited and the queue term is zero by definition. An experiment that leaves the default in place would compare methods on travel time and predicted corridor load only, and would not test queue-aware assignment. The methodology therefore configures finite service rates for the primary scenarios and states them as modelled constraints.

### **2.7 Reproducibility, Verification, and Standardisation**

Smažinka et al. (2026) identify standardisation and validation as open problems. Cuesta et al. (2017) show that different tools can diverge under similar conditions. A comparative study therefore needs more than a single successful run. It needs seeded repetitions, documented parameters, software verification, and a clear statement of what is and is not measured.

The present simulator supports this in three ways. First, each agent owns a random stream seeded from the run seed and the agent serial, so spawn positions, speeds, and pre-movement delays are reproducible for a fixed seed and layout. Second, the recorder stores run metadata, exit configuration, crowd and navigation parameters, per-agent samples, route assignments, evacuation events, optimizer events, and a final summary. Third, the optimizer can be disabled entirely, leaving the original logit behaviour as a control.

Determinism is not absolute. Real-time repath timers and frame scheduling can change trajectories even with the same seed, and a single-run contact-force peak is not a stable statistic. The methodology therefore treats repeated seeds and same-seed repeats as separate sources of variability, and it defines the stability statistic rather than calling results "consistent" by inspection.

### **2.8 Synthesis and Research Gap**

The literature establishes four points. Evacuation simulation is sensitive to modelling assumptions. Pedestrian dynamics can generate congestion and clogging from local interactions. Multi-exit assignment, exit choice, and guidance have each been studied at the building, network, or behavioural level. A\*, ACO, PSO, local search, and network flow are each well established in isolation.

The gap is narrower than "no one has studied congestion". Within the studies reviewed here, the literature does not report a controlled comparison of several multi-exit assignment approaches inside **one pedestrian-level simulator**, using the same pedestrian model, navigation layer, objective, and defined budget rule, and reporting both the optimizer's predicted cost and the measured evacuation outcome. Some studies compare algorithms on abstract graphs; some optimise a layout or a guidance strategy; some evaluate one assignment rule inside a crowd model. Those are related contributions, but they do not provide the specific comparison this study proposes.

This study addresses that gap. It does not claim that congestion-aware assignment is new, and it does not claim to be the first comparative study. It claims a comparative evaluation protocol: one simulator, one objective, multiple algorithm families, measured outcomes, and an explicit prediction-error analysis. A central contribution is the paired analysis of predicted and measured performance. A method can lower its internal objective while worsening the simulated evacuation; reporting both makes that visible.

The study makes three contributions:

1. **A controlled comparison protocol.** Comparing several assignment approaches under the same pedestrian model, navigation, map, objective, and seed set is a controlled experimental contribution.
2. **A predicted-versus-measured analysis.** Reporting both the optimizer's estimate and the simulator's outcome, and analysing their error, is more informative than ranking methods by their own objective.
3. **A comparative algorithm evaluation.** Comparing greedy, local-search, metaheuristic, and network-flow methods is useful, but the review does not establish that no closely related comparison exists. The study therefore claims a comparison protocol, not priority.

**Table 1. Comparison matrix of related studies**

> Rows are based on the cited records and abstracts; the full texts still need to be checked before the method and evaluation columns are treated as final (see Appendix B, B.4).

| Study | Main problem | Method | Simulation level | Evaluation | Relevance or limitation |
|---|---|---|---|---|---|
| Abdelghany et al. (2014) | Optimal evacuation of large crowded facilities | Optimisation framework for facility evacuation | Building / network | Evacuation plan performance | Directly relevant to assignment; not a multi-family pedestrian-level comparison |
| Song et al. (2018) | Exit assignment in pedestrian evacuation | Improved Social Force Model and exit-assignment strategy | Pedestrian simulation | Evacuation performance | Directly relevant; evaluates a proposed strategy rather than several families |
| Hao et al. (2014) | Exit selection with multiple exits | Exit-selection strategy | Pedestrian simulation | Evacuation simulation outcomes | Relevant to multi-exit choice; not a common-objective algorithm comparison |
| Fu et al. (2021) | Evacuation optimisation in a multi-exit building | Simulation-based optimisation | Building | Evacuation performance | Relevant setting; conference-level study |
| Wu et al. (2021) | Multi-exit subway station evacuation | Partition and local railing optimisation | Building / station | Evacuation performance | Layout optimisation rather than assignment-algorithm comparison |
| Kurdi et al. (2018) | Effect of exit placement on evacuation | Exit-placement optimisation | Building | Evacuation plans | Relevant to exit configuration, not assignment rules |
| Guo (2018) | Dynamic pedestrian flow assignment | Potential-based flow assignment | Pedestrian flow model | Assignment behaviour | Directly relevant to dynamic assignment; not a multi-family empirical comparison |
| Zhang and Jia (2020) | Guidance with multiple exits | Hybrid multiscale optimisation | Pedestrian / guidance | Evacuation performance | Relevant to multi-exit control; guidance rather than assignment comparison |
| Chen and Zhan (2008) | Simultaneous vs staged urban evacuation | Agent-based simulation | Urban road network | Comparative strategy performance | Comparative, but urban scale |
| Koo et al. (2013) | Evacuation strategies for people with disabilities | Comparative simulation | High-rise building | Strategy performance | Comparative, but building-strategy level |
| Vermuyten et al. (2016) | Review of evacuation optimisation models | Literature review | Multiple levels | Methods and objectives | Supports the need for controlled comparison; not an experiment |
| Hoogendoorn and Daamen (2005) | Pedestrian behaviour at bottlenecks | Empirical and modelling study | Pedestrian | Capacity and behaviour | Supports bottleneck and capacity assumptions |
| Seyfried et al. (2005) | Fundamental diagram of pedestrian flow | Empirical measurement | Pedestrian | Density–speed–flow | Supports congestion measurement and capacity limits |
| Nirwana et al. (2024) | Multi-origin, multi-destination routing | MVMG with ACO; comparison with Dijkstra and BFS | Graph / route network | Reported evacuation time and efficiency | Supports optimisation for multi-destination routing; not pedestrian-level |
| Yang et al. (2025) | Flood evacuation routing | Hydrodynamic model plus congestion-aware optimisation | Road network | Route optimisation outcomes | Shows congestion-aware routing is established; different scale |
| Ishida and Miki (2026) | Hazard-aware route planning to shelters | Geographic information, risk mapping, road-network analysis | Geographic / road network | Route planning and usability | Different focus from indoor multi-exit assignment |
| Cuesta et al. (2017) | Validation of egress models | Comparison of several tools against school drill data | Building egress | Observed versus simulated outcomes | Supports validation and single-simulator design |
| Smažinka et al. (2026) | Review of evacuation simulation tools | Literature review | Multiple levels | Capabilities and challenges | Establishes validation and standardisation gaps |
| Helbing and Molnár (1995) | Pedestrian movement model | Social Force Model | Continuous pedestrian | Model behaviour | Provides the movement layer; not an assignment method |
| Helbing et al. (2000) | Escape panic and crowd dynamics | Social Force Model with panic effects | Continuous pedestrian | Emergent clogging and arching | Explains why capacity and density matter |
| Helbing et al. (2005) | Self-organised crowd dynamics | Experiments, simulations, design solutions | Pedestrian / building | Crowd dynamics and design | Supports the SFM and design motivation |
| Weidmann (1993) | Free walking-speed distribution | Empirical measurements | Pedestrian | Speed distribution | Source of the desired-speed distribution |
| Moussaïd et al. (2011) | Simple rules and crowd disasters | Behavioural modelling and analysis | Pedestrian | Lane formation and crowd phenomena | Supports anisotropic local interaction |
| Haghani and Sarvi (2016) | Exit choice in normal and emergency egress | Empirical behavioural study | Pedestrian | Exit-choice behaviour | Shows why a simple distance rule is incomplete |
| Lovreglio et al. (2014) | Exit choice in emergency evacuation | Random-utility discrete-choice model | Pedestrian | Choice model | Supports the logit baseline's behavioural form |
| **This study** | **Comparison of multi-exit assignment methods** | **Ten conditions under one objective and simulator; common wall-clock budget for budgeted methods** | **Pedestrian-level 3D voxel simulation** | **Measured time, density, queues, contact, computation, prediction error** | **Adds a controlled comparison and prediction-error analysis; exit-only, simulation-only** |

**Table 2. What the literature establishes and what this study adds**

| Established in the literature | Still open | How this study addresses it |
|---|---|---|
| Pedestrian interactions generate congestion and clogging | How much of the outcome is attributable to the assignment method rather than the crowd model | Holds the crowd model, map, seeds, and parameters constant across conditions |
| Congestion-aware routing improves network-level evacuation in some studies | Whether assignment methods differ at the pedestrian level once queues and density are measured | Compares distance-only, capacity-aware, congestion-aware, search, metaheuristic, and flow methods on measured outcomes |
| Multi-exit assignment and guidance have been studied at building, network, and behavioural levels | Whether several algorithm families have been compared under one objective and simulator with a defined budget rule | Uses a common objective and a defined budget rule; reports seed/final costs and actual effort |
| ACO, PSO, local search, and network flow are established methods | How they compare when their implementations are hybrids or relaxations | Reports seed cost, final cost, split cohorts, and rounding |
| Simulation results depend on model assumptions | Whether optimizer predictions agree with simulated outcomes | Reports predicted-versus-measured completion time and its error |
| Validation requires observed data | Whether an indoor multi-exit assignment comparison can be validated without a real drill | States the limitation explicitly: software verification and internal consistency only |

# **CHAPTER 3 — RESEARCH METHODOLOGY** {#chapter-3-research-methodology} [REVISED]

### **3.1 Research Design** [BLUEPRINT]

The study uses a quantitative, experimental, comparative design. The independent variable is the assignment condition (ten levels). The primary dependent variable is total evacuation completion time. Secondary dependent variables are average and distributional evacuation time, exit distribution, peak and time-weighted mean density, queue length and waiting time, contact-force exposure, route changes, solver time, pipeline time, and predicted-versus-measured error.

The design is **repeated-measures across seeds**: every condition is run with the same seed list so that spawn positions, speeds, and pre-movement delays are matched as closely as the implementation allows. The environment is fixed within a scenario. Scenario is a blocking factor, not a treatment. The primary analysis uses the two fixed-environment scenarios; the scale and disruption scenarios are secondary and are analysed separately. The primary inferential test is run separately for S1 and S2, not pooled across scenarios.

The design supports causal language about **differences among the implemented conditions under the specified simulation**, not about evacuation in real buildings.

### **3.2 Research Variables** [BLUEPRINT]

**Table 3. Variables and controls**

| Type | Variable | Operationalisation |
|---|---|---|
| Independent | Assignment condition | Ten levels: logit baseline (optimizer off), nearest, equal split, greedy capacity, greedy congestion, local search, ACO, PSO, static flow, time-expanded flow |
| Blocking | Random seed | Fixed list of ten seeds, identical across conditions within a scenario |
| Blocking | Scenario | Symmetric four-exit (S1), asymmetric four-exit (S2); scale and disruption omitted after the density pilot |
| Primary dependent | Total evacuation completion time | Last admission minus run start, in simulation seconds |
| Secondary dependent | Average, median, P95, maximum individual evacuation time | Spawn-to-admission per evacuated agent |
| Secondary dependent | Exit distribution | Accepted count and share per exit; assigned count at end |
| Secondary dependent | Congestion | Peak local density; time-weighted mean of the per-sample mean local density |
| Secondary dependent | Queue behaviour | Current and peak queue length; average and maximum wait; utilisation when service rate > 0 |
| Secondary dependent | Contact exposure | Peak force; loaded P99; agent-seconds above 2 kN and 3 kN; non-zero sample fraction |
| Secondary dependent | Stability | Route changes and route switches per agent; same-seed repeat differences |
| Secondary dependent | Computational cost | Solver time per solve; cumulative pipeline time (capture + solve + apply) |
| Secondary dependent | Prediction error | Measured total minus predicted completion from run start; remaining-time error; absolute and percentage error |
| Controlled | Map, spawn cells, population, speed distribution, pre-movement distribution | Same fixture/layout and same seed across conditions; 1.0 m spawn clearance; 6.0 s pre-movement mean |
| Controlled | Crowd model and navigation parameters | Same Social Force, kinematic, graph, flow-field, and congestion-heat settings |
| Controlled | Exit configuration | Same exits, positions, service rates, queue limits, retention policy |
| Controlled | Objective and search settings | Balanced weights (1.0, 0.4, 0.3); 4 m cohorts; 60 cohort cap; 2000 ms wall-clock limit for C5–C7; actual effort reported for all |
| Controlled | Solve policy | S1/S2 single solve with first solve at start; S3/S4 omitted; the 0.10 hysteresis and 2 s re-solve gap are implemented but inactive after the single solve |
| Controlled | Measurement settings | 30 Hz physics; 0.25 s recording interval; same run horizon; run-relative time fields |
| Measured nuisance | Real-time scheduling | Same-seed repeat sub-study was not run; across-seed variance is reported instead |

### **3.3 Flow of the Study** [BLUEPRINT]

1. Prepare and freeze the scenario fixture: 30 × 20 m floor for S1/S2, exits, spawn cells, service rates, spawner quotas, solve policy, and runtime exports. The experiment fixture creates a fresh isolated grid; it does not reuse the open save's terrain.
2. Verify the build: run the headless harnesses and the experiment preflight; confirm the fixture builds with the expected exits and capacity, and that no live agents or stale exits remain.
3. For each scenario, for each seed, for each condition:
   1. build/reset the frozen fixture and clear previous experiment placeables;
   2. set the seed and confirm the population parameters;
   3. configure the condition (optimizer off, or optimizer on with the specified algorithm and solve policy);
   4. start the recording and the run; the first solve occurs at run start for S1/S2;
   5. run to completion or to the pre-registered horizon;
   6. stop/reset and label the demo with scenario, condition, seed, and build;
   7. export the summary, per-agent records, per-exit records, optimizer solves, convergence, and routes.
4. Validate each run against the A/B checklist: same seed, same layout, same exit configuration, same objective and budget settings, no manual edits.
5. Run the same-seed repeat sub-study on one condition to estimate scheduling variance.
6. Analyse in external statistical software; produce tables and figures; do not analyse inside the engine.
7. Report all conditions, including those that perform poorly; do not select the best run.

### **3.4 Research Environment** [BLUEPRINT]

**Table 4. Research environment**

| Item | Value |
|---|---|
| Engine | Godot 4.7.2 stable |
| Build | `config/version` 0.1.0 plus engine version/commit; record the manifest fingerprint |
| Renderer | `mobile` |
| Physics | 30 Hz, fixed timestep |
| Operating system | Windows 11 (record exact build) |
| Hardware | Record CPU, GPU, RAM, storage; pilot used an NVIDIA RTX 5060 Laptop GPU |
| Scenario size | 30 × 20 m S1/S2 with 150 agents; four exits |
| Initial population | 1.0 m spawn clearance; 0.25 persons/m² in S1/S2 |
| Exit geometry | 1 m radius, 2 m tall trigger cylinder; service rate as configured |
| Solve policy | S1/S2 single solve; S3/S4 omitted |
| Recording | `SimRecorder`, 0.25 s sampling, paths recorded, run-relative timestamps |
| Analysis | Python (standard library, pandas/SciPy optional) or R; record versions |

The hardware is part of the environment because solver and pipeline times are wall-clock measurements. If the analysis machine differs from the experiment machine, only the recorded times are used.

**Density pilot (not a study result).** The 300-agent S1 cell with finite 1.2 persons/s exits did not complete: 115 agents remained active at the 300 s horizon, standing above the exit trigger after the scene-isolation fix. A 150-agent S1 cell completed 150/150 in 56.8 s simulation / 60.8 s wall. The study therefore uses 150 agents for S1/S2, not 300; S3/S4 are omitted. The 300 s horizon is retained.

### **3.5 Research Instruments** [BLUEPRINT]

**Table 5. Instruments and their role**

| Instrument | What it provides | Role in the study |
|---|---|---|
| Simulation scene | Voxel map, exits, spawners/populator, agents | Runs the experiment |
| Experiment fixture builder | Fresh isolated grid, exits, spawners, solve policy | Replaces the open save with the frozen scenario |
| Batch experiment runner | Manifest-driven cells, seeds, repeats, resume, validation, export | Executes the design and records the run manifest |
| Social Force solver | Pair forces, contact force, density | Produces the movement and congestion outcomes |
| Navigation graph and flow fields | Weighted A\* paths; optional per-exit flow fields | Held constant; carries agents to assigned exits |
| Optimizer panel | Condition, objective, cohort size, budget, solve controls, assignment overlay | Sets and monitors the treatment |
| Optimizer bridge | Snapshot, solve, validate, apply, re-solve, adoption | Applies assignments and records the solve |
| `SimRecorder` | Run metadata, 0.25 s agent/exit samples, route/evacuation/queue/contact/optimizer events, summary | Source of all measured outcomes |
| Demo Player | Timeline, agent inspection, route/exit/density/contact views | Inspection and diagnosis, not statistical input |
| Demo Comparer | Synchronized 2–6 run comparison, final summary, verdict, configuration diff | Cross-run checks and figures |
| F4 results panel | Measured summary and predicted makespan | Quick verification of predicted-versus-measured |
| Headless harnesses | Optimizer, navigation, recording, restore, scale tests | Software verification before data collection |
| Analysis script | Tidy tables, descriptive/inferential summary, figures | Treatment of data and Chapter 4 tables |

### **3.6 Experimental Conditions** [BLUEPRINT]

**Table 6. Conditions and implementation details**

| ID | Condition | Family | What it decides | Notes |
|---|---|---|---|---|
| C0 | Logit baseline | Behavioural control | Each agent draws an exit from the logit model | Optimizer off; the system's default |
| C1 | Nearest exit | Control | Each cohort to the shortest-travel exit | Ignores queues and crowding |
| C2 | Equal split | Control | Balance assigned counts across exits | Ignores geometry |
| C3 | Capacity-aware greedy | Greedy | Largest cohorts first, full objective per candidate exit | Fast and deterministic |
| C4 | Congestion-aware greedy | Greedy | Price the marginal queue and corridor delay of each placement | Congestion-aware baseline |
| C5 | Local search | Local optimisation | Single-cohort moves and pair swaps from a greedy seed | Practical reference; seeded and budgeted |
| C6 | ACO | Metaheuristic | ACS construction, congestion-priced heuristic, local-search seed, polish | Hybrid; report seed cost and final cost |
| C7 | PSO | Metaheuristic | Random-key swarm seeded by local search | Hybrid; report seed cost and final cost |
| C8 | Static min-cost flow | Network optimisation | Source–cohort–exit–sink flow with FIFO service bins | Relaxation; rounded to one exit per cohort |
| C9 | Time-expanded min-cost flow | Time-dependent network optimisation | Exit–time-bin network with holdover and service arcs | Relaxation; includes arrival timing |
| — | Exhaustive search | Exact reference | All cohort-to-exit combinations | Small synthetic instances only; not a main condition |
| — | Flow assignment | Helper | Rounds and initialises the flow models | Not a separate condition |

The experiment has **ten conditions** (C0–C9): one behavioural baseline and nine experimental assignment conditions. The program exposes ten selectable optimiser algorithms including exhaustive search, but exhaustive is used only as an exact reference on small instances. The two rows marked “—” are references, not conditions. The paper does not call all ten conditions “optimization algorithms”.

All optimised conditions use the same balanced weights, cohort size (4 m), cohort cap (60), and the same 2000 ms wall-clock limit for the budgeted search conditions (C5–C7). C0 has no solver; C1–C4 are deterministic or greedy and are reported at their actual time; C8–C9 are fixed two-pass models reported at their actual time. The budget is chosen so that local search is not starved while completing its seed; a 250 ms sensitivity check is reported separately for the three iterative methods.

Algorithm settings are fixed and recorded: the standalone local-search condition uses four passes with single-cohort moves and pair swaps (the ACO/PSO seed uses two passes); ACO uses 16 ants, 40 iterations, ACS selection with *q*₀ = 0.7, α = 1, β = 2, evaporation 0.1, and a stagnation reset after 12 iterations; PSO uses 24 particles, 60 iterations, inertia 0.72, *c*₁ = *c*₂ = 1.49, and velocity clamp 0.35. ACO and PSO cap the local-search seed at 70% of the budget; ACO runs ants until 85% of the budget and reserves 15% for polish, while PSO gives the swarm the remaining time. The reported split is the *actual* seed/ant/polish time, not the cap. Both use a private random stream seeded from the run seed and environment version, never the crowd's stream. The number of iterations completed, whether the budget stopped the search, the seed cost, the final cost, and the nearest-exit guard are recorded for every solve.

**Solve policy.** S1/S2 use a single-solve policy: the first accepted solve is requested at run start, and the queue, spawn, environment, and periodic triggers are disabled for the rest of the run. S3/S4 were dropped; they are not part of the reported design. The effective mode is recorded in every run.

#### **3.6.1 Control Conditions and Their Information Sets**

The first three conditions are distinct reference policies, not interchangeable algorithms. Their interpretation depends on what information they use.

- **C0 — Logit baseline.** Each agent draws an exit from a multinomial logit model over distance, local exit density, visibility, and per-agent familiarity, with Gumbel noise. It represents the simulator's default behaviour with the optimizer off. It has no solver. Its across-seed variation therefore combines crowd stochasticity, choice noise, and real-time scheduling; it is reported separately and is not attributed to search.
- **C1 — Nearest exit.** Each cohort is assigned to the exit with the shortest predicted travel time. The rule is deterministic and uses distance only; it ignores queues, density, visibility, and familiarity. It tests whether global assignment improves on a distance-only rule.
- **C2 — Equal split.** Assigned counts are balanced across exits. The rule is deterministic and uses counts only; it ignores geometry, queues, and density. It tests whether even distribution alone improves on distance-based assignment.

These controls answer different questions. C0 versus C1 isolates global assignment from local choice. C1 versus C3/C4 isolates the value of capacity and congestion information. C3/C4 versus C5–C9 isolates the value of search or flow optimisation. The study must not describe C0 as an optimizer, or C1/C2 as approximations of the logit policy.

#### **3.6.2 What “Common Budget” Means**

“Common budget” in this study means a **wall-clock limit inside the budgeted search algorithms**, not equal computational effort across all families.

- The 2000 ms limit applies to C5 (local search), C6 (ACO), and C7 (PSO). It covers seed construction, the search loop, and any final polish (ACO), as enforced inside those algorithms.
- It does **not** cover snapshot capture, per-exit cost-field baking, the manager's final evaluation of the returned assignment, or applying assignments. Those are reported separately as **pipeline time**.
- C0 is a stochastic behavioural control with no solver; C1–C4 are deterministic or greedy. None is budgeted. Their actual solver and pipeline times are reported.
- C8 and C9 are fixed two-pass flow models and are not budgeted. Their actual times are reported, including seeding, flow solving, rounding, congestion repricing, and final selection.

For every solve, the study reports solver time, pipeline time, number of objective evaluations, initial seed cost, final cost, best-so-far cost over time for iterative methods, and the termination reason (budget, iteration limit, or early stop). Equal wall-clock time does not imply equal evaluation counts; the evaluation count is the auditable measure of effort. The main comparison uses 2000 ms so that local search is not starved while completing its seed; a 250 ms sensitivity check is reported separately for C5–C7.

#### **3.6.3 Rounding of Network-Flow Outputs**

The two flow models are relaxations: a cohort may split between exits. The result is rounded to the exit with the largest flow for that cohort, with travel time as the deterministic tie-break. The number of split cohorts is reported. Rounding is performed inside the flow solver and is included in the reported flow-model time; it is not charged against the 2000 ms search budget because the flow models are not budgeted. After rounding, both models run a congestion-repricing pass and return the better of the rounded flow result and the congestion-aware greedy seed. The flow cost, seed cost, kept-seed flag, and split count are recorded, so the reported assignment is auditable.

### **3.7 Scenarios and Exit Configuration** [BLUEPRINT]

**Table 7. Scenarios**

| Scenario | Agents | Floor (m) | Exits | Service rates (persons/s) | Solve policy | Purpose |
|---|---:|---|---:|---|---|---|
| S1 symmetric | 150 | 30 × 20 | 4 | 1.2 / 1.2 / 1.2 / 1.2 | Population at run start; single solve at start; no re-solve | Primary comparison with balanced capacity |
| S2 asymmetric | 150 | 30 × 20 | 4 | 1.6 / 1.1 / 0.7 / 0.4 | Population at run start; single solve at start; no re-solve | Primary comparison with unequal capacity |
| S3 scale | — | — | — | — | Omitted after the 300-agent density pilot | Not reported |
| S4 disruption | — | — | — | — | Omitted after the 300-agent density pilot | Not reported |

All scenarios use a 1.0 m spawn clearance, a 6.0 s mean pre-movement delay (lognormal, shape 0.7, 45 s truncation), four exits, and the same Social Force and navigation settings. The primary horizon is 300 simulation seconds; S3/S4 are omitted.

Justification for finite service rates: with the default rate of zero, admission is unlimited and the queue term is zero, so queue-aware methods cannot be distinguished from distance-only methods. Finite rates make the assignment problem include a modelled bottleneck. The rates are declared as model inputs, not door measurements. All primary scenarios in Table 7 use finite rates; no primary run uses rate 0. If a run used rate 0, the queue term would be identically zero and the condition would not be described as queue-aware.

Justification for 150 agents in S1/S2: the one-shot population tool enforces a 1.0 m spawn clearance, approximately two body diameters. A 30 × 20 m fixture has 600 one-metre cells and fits 300 agents geometrically, but the 300-agent pilot did not complete: 115 agents remained active at the 300 s horizon. At 150 agents the S1 cell completed 150/150 in 56.8 s. The study therefore uses 150 agents, an initial density of 0.25 persons/m², and reports the 300-agent failure as a design finding. Populations are created at run start and frozen until Start.

**Table 7b. Run-count budget**

| Block | Cells |
|---|---:|
| S1 (10 conditions × 10 seeds) | 100 |
| S2 (10 conditions × 10 seeds) | 100 |
| S3 (omitted) | 0 |
| S4 (omitted) | 0 |
| **Primary total** | **200** |
| Same-seed repeats (optional) | 18 |
| 250 ms sensitivity check (optional) | 60 |
| **Full planned budget if optional blocks run** | **278** |

The pilot measured ~60 s wall and 6.7 MB per 150-agent cell; the 200-cell batch is therefore about 3-4 h and 1.3-1.5 GB. The optional repeats and sensitivity block are reported only if run.

### **3.8 Data-Gathering Procedure** [BLUEPRINT]

1. **Freeze the build and fixture.** Record the project version, engine version, renderer, physics tick, fixture dimensions, exit ids, solve policy, and runtime exports. Do not edit placeables between runs.
2. **Run the dry run, then the fixture preflight.** `experiment_dry_run` validates the manifest and cell grid; the runner then builds and validates the fixture before each cell. The builder refuses a population above its computed capacity and records the exit set, floor, clearance, and solve policy.
3. **Set the seed.** Use the pre-registered seed list (1001–1010). The runner resets and reseeds before every cell.
4. **Set the condition.** For C0, leave the optimizer off. For C1–C9, enable the optimizer, select the condition, balanced mode, cohort size 4 m, max cohorts 60, 2000 ms budget, and the scenario's solve policy. In S1/S2, set `solve_mode = single` and `first_solve_delay = 0`; the runner requests the first solve at run start and disables queue, spawn, environment, and periodic triggers.
5. **Start recording and run.** Start the run, let it reach completion or the pre-registered horizon, then stop/reset. A run that does not evacuate every spawned agent is marked incomplete; it is not treated as a fast run.
6. **Label and export.** The runner writes the cell id (`scenario|condition|seed|repeat`) and exports the summary, per-agent records, per-exit records, optimizer solves, convergence trace, routes, and data dictionary.
7. **Repeat.** Run every condition with every seed. Do not skip a condition because it performs poorly.
8. **Repeat a subset for reliability.** Run C0, C1, and C5 three times with the same seed (for example, 1001) using the repeat manifest. C0's repeats estimate the combined choice-noise and scheduling variation of the behavioural baseline; C1 and C5 estimate scheduling variation for deterministic and search-based conditions.
9. **Run the sensitivity check.** Run C5–C7 with a 250 ms budget using the sensitivity manifest; report the result separately.
10. **Validate the run.** Check the manifest for the seed, layout signature, exit configuration, navigation/flow-field setting, objective weights, cohort settings, budget, solve mode, first-solve delay, hysteresis, spawn clearance, pre-movement distribution, and optimizer configuration. Reject any run with a changed map, a different objective, a different solve policy, or a different service rate.

**Run horizon, completion, and incomplete runs.** The horizon is 300 simulation seconds for S1/S2; S3/S4 are omitted. A run is **complete** when every spawned agent has an evacuation record and no spawned agent died. A run is **incomplete** when at least one spawned agent lacks an evacuation record or died before admission at the horizon; it is retained in the descriptive table and is not treated as a fast run. The primary complete-case test uses complete runs only. A sensitivity analysis assigns the horizon as the completion time for incomplete runs and includes them; if the conclusion changes, both results are reported. Individual evacuation times are not imputed. A run aborted by a software error is excluded and logged separately; it is not counted as an incomplete evacuation.

### **3.9 Measurement Definitions** [BLUEPRINT]

**Table 8. Operational definitions of measurements**

| Measurement | Operational definition | Unit | Source |
|---|---|---|---|
| Total evacuation completion time | Last recorded admission minus run start; 0 if nobody evacuated, treated as missing/incomplete, not as fast | s | `summary.total_evacuation_time` |
| Individual evacuation time | Spawn to admission for an evacuated agent; includes pre-movement | s | `evacuation.evacuation_time` |
| Average / median / P95 / maximum | Summary statistics over evacuated agents; P95 uses the nearest-rank method; report the evacuated count | s | `summary` fields |
| Exit distribution | Accepted count and share per exit; assigned count at end | agents; % | exit rows and summary |
| Local density | Same-floor agents within 1.4 m, **including the agent itself**, divided by π(1.4)² | agents/m² | per-agent density |
| Peak density | Maximum local density over all agents and samples | agents/m² | `summary.global_max_density` |
| Peak density time | Run-relative time of the peak sample; absolute time also exported | s | `summary.peak_density_time` |
| Time-weighted mean density | Time-weighted mean of the per-sample mean local density | agents/m² | `summary.global_average_density` |
| Queue length | Agents waiting at an exit | agents | exit current/peak queue |
| Queue waiting time | Enqueue to service start for admitted agents; rejected agents counted separately | s | exit average/max wait |
| Utilisation | Admissions per second over the run divided by the configured service rate; undefined when rate = 0 | ratio / % | exit row |
| Contact force | Soft-body force in newtons; report peak, loaded P99 (non-zero contact samples), and exposure above 2 kN and 3 kN | N; agent-s | contact statistics |
| Route changes / switches | Number of route assignments and destination switches per agent; the initial assignment counts as a change | count | agent row, summary |
| Solver time | `computation_time_ms` for the solve only | ms | optimizer result |
| Pipeline time | Snapshot capture + solve + apply, measured at the bridge | ms | optimizer event `total_usec` |
| Cumulative solver time | Sum over all solves in a run | ms | optimizer events |
| Predicted remaining time | Optimizer's FIFO/makespan estimate from the solve to completion; does not include pre-movement | s | `estimated_completion_time` |
| Predicted completion (from start) | First accepted solve time plus predicted remaining time | s | derived |
| Prediction error | Measured total minus predicted completion from start; the remaining-time error is also reported | s; % | derived |
| Coverage | Assigned fraction, adopted agents, logit fallback, commitment-skipped, hysteresis-held, first/last assignment | agents; fraction; s | `summary.coverage` |
| Solve count | Number of optimizer solves, including rejected and unchanged solves | count | `summary.optimizer` |
| Run consistency | Across-seed CV with 95% bootstrap CI; same-seed absolute difference and ICC(2,1) | - | derived |
| Complete run | Every spawned agent has an evacuation record and no spawned agent died | bool | summary |

Two limitations must remain explicit: service rate is a modelled admission policy, not door geometry; and contact force is a simulation diagnostic, not an injury measure.

### **3.10 Scoring Procedures** [BLUEPRINT]

Two scores are reported and never conflated.

**Optimizer score.** The optimizer minimises

`J = (w_T·T + w_D·(D/N) + w_Q·(Q/N)) / T_ref + 1,000,000·V + 10,000·M`

where *T* is the predicted makespan, *D* and *Q* are predicted congestion and queue agent-seconds divided by the number of assigned agents *N*, *V* is the number of hard-constraint violations, *M* is the number of unassigned agents, and *T_ref* is a reference-time divisor (1.0 when unset). The balanced preset is used for all conditions: *w<sub>T</sub>* = 1.0, *w<sub>D</sub>* = 0.4, *w<sub>Q</sub>* = 0.3. The raw totals, normalised terms, weights, violations, and missing count are recorded. A lower *J* means a better **predicted** assignment under the model, not a better evacuation.

**Measured score.** The primary measured score is total evacuation completion time. Secondary measured scores are the outcomes in Table 8. The measured score is what the inferential analysis compares.

**Fairness rules.** All conditions use the same objective, weights, cohort size, cohort cap, map, exits, service rates, and seed set. The budget is a 2000 ms wall-clock limit inside C5–C7 only; C0 has no solver, C1–C4 are deterministic or greedy and reported at their actual time, and C8–C9 are fixed two-pass models reported at their actual time. Equal wall-clock time does not imply equal computational effort, so every solve also reports objective evaluations, initial seed cost, final cost, best-so-far cost over time, and termination reason. ACO and PSO are reported as hybrids: the seed cost, final cost, iteration count, budget status, and nearest-exit guard are recorded. The flow models report flow cost, seed cost, kept-seed flag, split cohorts, and rounding. No condition is compared using a different objective or a different simulator. The full rule is in Sections 3.6.2–3.6.3.

### **3.11 Predicted-versus-Measured Analysis** [BLUEPRINT]

For each condition and scenario, compute both a from-start and a remaining-time comparison:

- **From-start:** `prediction_error = measured total − (first accepted solve time + predicted remaining)`.
- **Remaining at each solve:** `remaining_error = (measured total − solve time) − predicted remaining`. For a single first solve the two are algebraically the same; the per-solve rows show how the comparison changes when S3/S4 re-solve.
- **Bias** = mean error; **MAE** and **RMSE**; **MAPE** where measured is non-zero; Pearson and Spearman correlations across seeds; a Bland–Altman summary (bias and limits of agreement) (Bland & Altman, 1986).
- The optional re-solve study is omitted; if it is restored, report first-solve, last-solve, and per-solve errors separately. The headline comparison uses the first accepted solve; it is not a mixture of later solves.
- State that the optimizer's estimate excludes pre-movement and starts from the solve's positions; the from-start form adds the solve time but not the pre-movement delay. The measured total includes pre-movement, so part of a positive error is a known model omission, not necessarily a ranking error.

Report the error by condition and scenario. A method that lowers predicted cost while increasing measured time is a substantive finding, not a nuisance.

### **3.12 Treatment of Data** [BLUEPRINT]

1. **Unit of analysis and design.** One simulation run is one observation. Each primary scenario is analysed separately because S1 and S2 use different service rates; pooling them would confound scenario with condition. Within each scenario, the design is a one-factor repeated-measures design: condition (ten levels) is within-subject and seed (ten levels) is the blocking/repeated unit. The primary test is run separately for S1 and S2. A pooled model with scenario as an additional within factor may be reported as a secondary descriptive check, but it is not the primary test.
2. **Descriptive statistics.** For every condition and scenario: n, mean, standard deviation, median, interquartile range, minimum, maximum, and 95% confidence interval. Report the number of complete and incomplete runs and the number of non-evacuated agents.
3. **Assumption checks and decision rule.** Inspect distributions, outliers, and skew descriptively. With n = 10 per condition, normality and sphericity checks have low power, so a non-significant check is not proof that an assumption holds. The pre-specified primary test is therefore the Friedman test (Friedman, 1937), which does not require normality or sphericity. A repeated-measures ANOVA with Greenhouse–Geisser correction (Greenhouse & Geisser, 1959) is reported only as a descriptive cross-check. This rule is fixed before the data are analysed; the test is not chosen after seeing the p-value.
4. **Primary test and effect size.** Report the test statistic, degrees of freedom, p-value, and effect size: partial η² for the ANOVA or Kendall's W for Friedman, with a 95% confidence interval where the method supports one.
5. **Post-hoc comparisons.** The pre-specified family is nine comparisons per scenario: each C1-C9 condition against C0, the system's default behaviour. Use Wilcoxon signed-rank tests (Wilcoxon, 1945) with Holm correction (Holm, 1979), or paired t-tests with Holm correction if the normality assumption holds. Report the raw mean difference in seconds, the percentage difference, the 95% confidence interval (or Hodges–Lehmann estimate for the median difference), the adjusted p-value, and a rank-biserial or Cohen's *d*<sub>z</sub> effect size (Cohen, 1988). The family-wise alpha is .05, two-sided. **The full set of 45 pairwise comparisons is exploratory only**, because with ten seeds the smallest exact two-sided Wilcoxon p is 0.00195 while the smallest Holm threshold for 45 tests is 0.00111; a perfect separation cannot survive that correction. The nine-test C0 family has a threshold of 0.00556 and is attainable. The exact minimum p and the chosen family are stated before data collection.
6. **Secondary outcomes.** Use the same procedure within each outcome family (time distribution, exit distribution, density, queue, contact, computation, prediction error), label the results exploratory, and apply Holm correction within the family. Do not claim confirmatory significance for a secondary outcome.
7. **Consistency and stability.** Define the across-seed stability statistic as the coefficient of variation of total evacuation time (SD/mean) with a bootstrap 95% confidence interval (2,000 resamples; Efron & Tibshirani, 1993). For same-seed repeats, report the absolute differences and the ICC(2,1) two-way random, absolute-agreement, single-measures coefficient (Shrout & Fleiss, 1979). A condition is described as "stable" only if its CV is below 10% and every run in the condition is complete; this threshold is a descriptive convention, not a significance test. C0's variation combines choice noise with scheduling noise and is reported separately from C1–C9.
8. **Missing data and incomplete runs.** Do not impute individual evacuation times. The primary complete-case test uses complete runs only. A sensitivity analysis assigns the horizon (300 s for S1/S2) as the completion time for incomplete runs and includes them; if the conclusion changes, both results are reported. A run aborted by a software error is excluded and logged; it is not treated as an incomplete evacuation.
9. **Software and reproducibility.** Record the analysis software and versions; keep the extraction script and the exported tables with the manuscript. Report exact p-values, not only significance stars, and report all conditions, including those that perform poorly.

**Sensitivity.** Ten seeds per condition is a small repeated-measures design. The study does not claim a priori statistical power. After the pilot, the observed paired-difference standard deviation will be used to report the minimum detectable difference for a paired t-test at α = .05 (two-sided) and power = .80: `MDE = (t_crit + t_power) · SD_diff / √n`. The Wilcoxon minimum attainable p is reported alongside it. A non-significant result is reported as inconclusive, not as evidence of equivalence.

No statistical significance is claimed from a single run. No "best run" is reported as the condition's result.

### **3.13 Implemented Simulation and Optimizer Specification** [BLUEPRINT]

This section records the implementation that the experiment holds constant. It is the technical reference for Chapters 1 and 3: the equations, parameters, and numerical rules are here, while Chapter 1 keeps the conceptual argument.

#### **3.13.1 Crowd Model**

For agents *i* and *j*, with body radii *r<sub>i</sub>*, *r<sub>j</sub>*, centre distance *d<sub>ij</sub>*, *r<sub>ij</sub>* = *r<sub>i</sub>* + *r<sub>j</sub>*, unit normal **n**<sub>*ij*</sub> from *j* to *i*, and tangential unit vector **t**<sub>*ij*</sub>:

```
f_ij = A exp((r_ij - d_ij)/B) w_ij n_ij                  (psychological repulsion)
     + k g(r_ij - d_ij) n_ij                             (body contact)
     + kappa g(r_ij - d_ij) [(v_j - v_i) . t_ij] t_ij    (sliding friction)
     + c [(v_j - v_i) . n_ij] n_ij                       (numerical dashpot)
```

where *g*(*x*) = max(0, *x*) and the anisotropic weight is

```
w_ij = lambda + (1 - lambda)(1 + cos(phi_ij))/2
```

with *φ<sub>ij</sub>* the angle between agent *i*'s desired direction and the direction toward *j*. The dashpot is a numerical damping term, not part of the published model. The force is evaluated once per pair and applied to both agents; the psychological magnitudes differ because the weight is per-agent, while contact and friction are equal and opposite.

The driving term is *dv<sub>i</sub>/dt* = (**v**<sub>*i*</sub><sup>0</sup> − **v**<sub>*i*</sub>)/*τ<sub>i</sub>* + **a**<sub>*i*</sub><sup>social</sup> + **a**<sub>*i*</sub><sup>wall</sup>, with *τ* = 0.5 s. Walls are the voxel grid: eight horizontal rays are sampled to 0.8 m from the body centre, and the first solid cell contributes −*A<sub>w</sub>* exp((*r<sub>i</sub>* − *d<sub>w</sub>*)/*B<sub>w</sub>*). A single one-block rise is a climbable step, not a wall.

The fixed crowd parameters are: *A* = 2000 N, *B* = 0.08 m, *λ* = 0.35, *k* = 120 000 N/m, *κ* = 240 000 kg/(m·s), *τ* = 0.5 s, body radius 0.25 m, body mass 78 kg, social cutoff 1.2 m, wall constants *A<sub>w</sub>* = 2000 N and *B<sub>w</sub>* = 0.08 m, acceleration clamp 120 m/s², and horizontal-speed clamp 4.0 m/s. The simulation runs at 30 Hz physics with three integration substeps (effective 90 Hz for the contact term).

#### **3.13.2 Desired Speed, Pre-Movement, and Baseline Exit Choice**

Desired speed is sampled once per agent from a truncated normal distribution with mean 1.34 m/s and standard deviation 0.26 m/s, clamped to 0.6-2.2 m/s (Weidmann, 1993). Pre-movement delay is lognormal with a configurable arithmetic mean (6.0 s in all experiment scenarios; 45 s truncation) and shape 0.7. These are literature-based priors, not a calibration to a specific building.

When the optimizer is off, exit choice is a multinomial logit draw over

```
U_j = -0.012 d_j - 3.0 rho_j + 1.5 visible_j + familiarity_j
```

where *d<sub>j</sub>* is the baked route length (or 1.2 × straight-line distance when no cost field exists), *ρ<sub>j</sub>* is local density at the exit within 2.0 m, *visible<sub>j</sub>* is a line-of-sight test, and *familiarity<sub>j</sub>* is a stable per-agent, per-exit value in [0, 0.8]. The temperature is 0.35. An assigned agent bypasses this draw until the assignment is cleared by rejection, path failure, exit unavailability, admission, or a mode change.

#### **3.13.3 Navigation**

A\* uses up to 16 neighbour moves: four straight, four flat diagonals with a corner rule, and eight one-block stair steps. Weighted costs penalise walls and exposed gaps and distinguish stairs (0.75), slabs (0.9), and full blocks (1.0). When flow fields are enabled, one cost field is baked per exit target cell and shared by every agent assigned to that exit; when disabled, each agent requests an A\* path. The current test scene sets `enable_flow_fields = false`; the experiment holds that setting constant. There is no per-group field and no alternative-route enumeration.

A reactive congestion heat is maintained from agents' stuck reports. Heat decays at 0.35/s, spreads to neighbours, and can raise path cost by up to a factor of three at full heat. It is a memory of recent difficulty, not a prediction of a proposed assignment.

#### **3.13.4 Assignment Problem and Objective**

The implementation groups agents into spatial cohorts at a 4 m bucket edge, with a default cap of 60 cohorts. Per-agent enumeration would be *E<sup>N</sup>*; the cohort search is much smaller. The objective is

```
J = (w_T T + w_D (D/N) + w_Q (Q/N)) / T_ref
    + violation_penalty * violations
    + missing_agent_penalty * missing_agents
```

where *T* is the predicted makespan in seconds, *D* is predicted corridor congestion delay in agent-seconds, *Q* is predicted exit waiting in agent-seconds, and *N* is the number of assigned agents. *D* and *Q* are divided by *N* so that per-agent seconds are comparable to the makespan. *T_ref* is 1.0 when unset; the violation penalty is 1,000,000 and the missing-agent penalty is 10,000. The balanced preset used in all optimized conditions is *w<sub>T</sub>* = 1.0, *w<sub>D</sub>* = 0.4, *w<sub>Q</sub>* = 0.3. Contact-force, route-switching, and hazard terms are not implemented; the "safety" and "disruption" presets reweight only the three implemented terms.

Exhaustive search is exact for small cohort counts. The two flow models are relaxations: a cohort may split between exits, and the result is rounded to the exit with the largest flow for that cohort, with travel time as the tie-break. The flow models are seeded with the congestion-aware greedy assignment, run a congestion-repricing pass from the rounded assignment, and return the better of the flow result and the seed. The split count, flow cost, seed cost, and kept-seed flag are recorded.

#### **3.13.5 Congestion Predictor**

For each cell crossed by a candidate route, lane width is a heuristic count of open downhill orthogonal neighbours (1–3 cells). Capacity is *q<sub>max</sub>* × width × cell length, with *q<sub>max</sub>* = 1.3 persons/(m·s). A compact cohort crosses a cell over its own length, not over the whole route, so the crossing time is `(platoon_length + cell_length)/speed`, floored by the route time. The predicted delay is multiplied by the cohort size to produce agent-seconds, then normalised per agent in the objective. Current measured heat is used only as a small prior (0.5 × heat), never as the prediction.

#### **3.13.6 Exit Admission and Queueing**

Each exit is a trigger cylinder (1 m radius, 2 m tall). With `exit_service_rate = 0`, admission is unlimited and the queue term is zero. With a finite rate *r*, arrivals enter a FIFO queue and are admitted one every 1/*r* simulation seconds; predicted completion is `max(arrival_i, completion_{i-1} + 1/r)`. A queue limit can reject over-limit arrivals, but it is modelled as a steep penalty rather than a hard constraint because a large crowd can make a hard limit infeasible. Receiving capacity binds only when evacuated agents are retained; it is therefore non-binding in the default configuration and is not a door width.

**Re-solve policy.** A single-solve run disables all re-solve triggers after the first accepted assignment. A continuous run polls queue growth, pending spawns, the environment version, and the exit signature, and also uses the 15 s periodic interval. A 4 m commitment radius prevents late reroutes at the doorway, a 2 s minimum gap prevents back-to-back solves, and the hysteresis rule replaces an existing assignment only when the new estimated cost improves by at least 0.10 (unless the environment changed or the old exit is unavailable). The export records the solve mode, changed/unchanged/held counts, and the first and last assignment times.

#### **3.13.7 Settings Held Constant**

The experiment fixes the 30 Hz physics tick, the crowd parameters above, the desired-speed and pre-movement distributions (6.0 s mean), the navigation weights and flow-field setting, the objective weights, the 4 m cohort size, the 60-cohort cap, the 0.25 s recording interval, the 2000 ms search budget for C5-C7, the 1.0 m spawn clearance, the solve mode (single for S1/S2; S3/S4 omitted), the first-solve delay (0 s for S1/S2), and the 0.10 hysteresis guard for saved plans. Each fixture uses a fresh isolated navigation grid, not the terrain of whichever save is open. Scenario-specific values (agent count, floor size, exits, service rates) are declared in Table 7. Any deviation is recorded in the run manifest and invalidates the run.

#### **3.13.8 Parameter provenance**

The following table separates literature values from engineering assumptions and tuning choices. It is the audit trail for every constant used in the study; values without a literature source are explicitly labelled.

| Parameter | Value | Source / basis | Type |
|---|---|---|---|
| Desired speed mean | 1.34 m/s | Weidmann (1993) | Literature |
| Desired speed SD | 0.26 m/s | Weidmann (1993); re-checked against Bosina and Weidmann (2016) | Literature |
| Desired speed truncation | 0.6-2.2 m/s | Keeps the distribution physical | Assumption |
| SFM *A* / *B* | 2000 N / 0.08 m | Helbing and Molnar (1995); Helbing, Farkas and Vicsek (2000) | Literature |
| Contact *k* / *κ* / *τ* | 120 000 N/m / 240 000 kg/(m·s) / 0.5 s | Helbing, Farkas and Vicsek (2000) | Literature |
| Anisotropy *λ* | 0.35 | Anisotropic SFM form; value chosen for moderate front/back asymmetry | Tuning |
| Body mass | 78 kg | Approximate adult mean (Helbing et al. use 80 kg) | Assumption |
| Body radius | 0.25 m | Member collision sphere; shoulder half-width | Design |
| Pre-movement delay | lognormal, mean 6.0 s, shape 0.7, truncation 45 s | Distribution form from Purser and Bensilum (2001) and Forssberg et al. (2019); the values are priors, not a calibration | Assumption |
| Exit-choice weights | -0.012 distance, -3.0 density, +1.5 visibility, +0.8 familiarity | Logit form from Lovreglio et al. (2014); weights are priors | Assumption |
| Exit service rates | 1.2 / 1.6, 1.1, 0.7, 0.4 persons/s | Scenario inputs; not door measurements | Assumption |
| Predicted specific flow *q<sub>max</sub>* | 1.3 persons/(m·s) | Congestion predictor; below the peak specific-flow literature values | Assumption |
| Contact-force thresholds | 2 kN / 3 kN | Diagnostic range informed by Li et al. (2020); not an injury threshold | Diagnostic |
| Density thresholds | 1.5 / 2.0 / 2.5 persons/m² | Fruin (1971) level-of-service bands; project-defined cut points | Diagnostic |
| Cohort size / cap | 4 m / 60 | Search granularity; sensitivity not yet run | Design |
| Search budget | 2000 ms | Wall-clock cap for C5-C7; 250 ms sensitivity planned | Design |
| Objective weights | 1.0 time / 0.4 congestion / 0.3 queue | Balanced preset; normative | Design |
| ACO parameters | 16 ants, 40 iterations, *q*₀ = 0.7, *α* = 1, *β* = 2, evaporation 0.1 | Dorigo and Gambardella (1997) for ACS; values are tuning choices | Tuning |
| PSO parameters | 24 particles, 60 iterations, inertia 0.72, *c*₁ = *c*₂ = 1.49 | Kennedy and Eberhart (1995); Clerc and Kennedy (2002) for constriction; values are tuning choices | Tuning |
| Local search | single-cohort moves + pair swaps, four passes | Hoos and Stutzle (2004) | Literature |
| Static flow | min-cost flow | Ahuja, Magnanti and Orlin (1993) | Literature |
| Time-expanded flow | time-expanded network | Hoppe and Tardos (2000); Ford and Fulkerson (1958) | Literature |

The table is deliberately conservative: no behavioural prior is presented as a measured constant, and no exit rate is presented as a door measurement. A sensitivity analysis over the pre-movement and exit-choice priors is future work.

### **3.14 Verification, Reliability, and Validity** [BLUEPRINT]

**Software verification.** The implementation is checked by headless harnesses covering cohort construction, the objective, the FIFO queue model, congestion prediction, reachability, determinism, exactness on small instances, all algorithm registrations, application and recording, demo restore, and a 600-agent scale test. The experiment harness is additionally checked for fixture capacity (a 150-agent primary fixture; the 300/600-agent cells were density diagnostics), fresh-grid isolation, per-scenario condition subsets, single-solve enforcement, run-relative time fields, aligned prediction export, tidy tables, and resume behaviour. The exact-search reference is used to confirm that no heuristic returns a better-than-exact cost on small instances, and that ACO/PSO/flow never return worse than their own seed or the nearest-exit guard. These checks establish that the code behaves as specified; they do not establish real-world validity.

**Internal consistency.** Same-seed repeats and across-seed repetitions quantify scheduling and seed variability. The study reports both rather than claiming bit-exact replay.

**Construct validity.** Total evacuation time is measured from run start to last admission, not from first movement; pre-movement is therefore included. Density is a local probe, not a spatial average. Contact force is a soft-body force. These definitions are stated so that the constructs are not overinterpreted.

**External validity.** The study uses one simulator, one implementation per algorithm, one objective preset in the primary comparison, and synthetic scenarios. It does not claim that the results transfer to real buildings, other crowd models, or other objective weights.

### **3.15 Ethical Considerations** [BLUEPRINT]

The study uses simulated agents only. It involves no human participants, no personal data, and no real evacuation drills. The scenarios are synthetic and the exits are modelled. Findings are reported with their limitations and are not presented as operational safety advice.

---

# **CHAPTER 4 — RESULTS AND DISCUSSION** {#results-and-discussion} [RESULTS]

### **4.1 S1 results** [RESULTS]

> **Scope.** 150 agents, 30 x 20 m S1 fixture, four exits at 1.2 persons/s, ten seeds, 150/150 evacuated in every cell. S2 uses the same fixture and rules with asymmetric service rates and is reported separately. Source tables and figures: `docs/analysis/S1_prelim/`.

**Table 9a. S1 descriptive outcomes (complete cells, n = 10 per condition)**

| Condition | Mean total (s) | SD | Median (s) | IQR (s) | P95 (s) | CV |
|---|---:|---:|---:|---|---:|---:|
| C0 Logit baseline | 64.05 | 9.66 | 62.52 | 57.80-70.33 | 83.47 | 0.151 |
| C1 Nearest | 43.39 | 7.21 | 42.02 | 38.93-44.37 | 59.93 | 0.166 |
| C2 Equal split | 45.44 | 7.08 | 44.52 | 40.70-48.23 | 58.10 | 0.156 |
| C3 Greedy capacity | 41.39 | 3.96 | 40.45 | 38.03-44.77 | 47.27 | 0.096 |
| C4 Greedy congestion | 42.62 | 7.83 | 40.37 | 38.17-41.07 | 59.87 | 0.184 |
| C5 Local search | 42.92 | 4.98 | 41.87 | 39.73-44.87 | 54.63 | 0.116 |
| C6 ACO | 40.69 | 4.99 | 39.78 | 36.47-45.23 | 49.60 | 0.123 |
| C7 PSO | 40.68 | 5.43 | 39.20 | 37.83-41.27 | 54.97 | 0.134 |
| C8 Static flow | 41.66 | 5.44 | 40.60 | 38.07-44.80 | 49.87 | 0.131 |
| C9 Time-expanded flow | 38.77 | 3.87 | 37.52 | 35.53-41.50 | 45.93 | 0.100 |

**Table 10a. S1 primary inferential result**

| Comparison | Test | Statistic | df | p | Effect size | Decision |
|---|---|---:|---:|---:|---|---|
| S1: ten conditions, total time | Friedman | chi2 = 29.280 | 9 | 0.000581 | Kendall W = 0.325 | Reject H0 |

The pre-specified family is the nine C1-C9 contrasts against C0, Holm-corrected. The minimum detectable difference for a paired t-test at alpha = .05, power = .80, n = 10 is approximately **7.04 s** (SD of differences 7.07 s). All observed C0 differences exceed this.

**Table 11a. S1 pre-specified contrasts against C0**

| Condition | Mean difference (s) | % difference | 95% CI | Holm p | Effect size (d) |
|---|---:|---:|---|---:|---:|
| C6 ACO | -23.36 | -36.47 | -27.74 to -19.29 | 2.24e-05 | -3.302 |
| C7 PSO | -23.37 | -36.49 | -27.41 to -18.98 | 2.49e-05 | -3.215 |
| C9 Time-expanded flow | -25.27 | -39.46 | -30.49 to -20.48 | 4.25e-05 | -2.967 |
| C8 Static flow | -22.39 | -34.96 | -28.51 to -16.56 | 0.000417 | -2.187 |
| C3 Greedy capacity | -22.65 | -35.37 | -29.16 to -15.99 | 0.000466 | -2.105 |
| C4 Greedy congestion | -21.43 | -33.46 | -28.25 to -15.71 | 0.000536 | -2.006 |
| C5 Local search | -21.13 | -32.99 | -27.89 to -14.66 | 0.000601 | -1.900 |
| C1 Nearest | -20.65 | -32.25 | -27.40 to -13.41 | 0.000871 | -1.706 |
| C2 Equal split | -18.61 | -29.06 | -26.47 to -10.06 | 0.001791 | -1.383 |

**Table 12a. S1 predicted-versus-measured error (optimized conditions)**

| Condition | Predicted mean (s) | Measured mean (s) | Bias (s) | MAE (s) | RMSE (s) | MAPE (%) | Pearson | Spearman |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| C1 Nearest | 39.01 | 43.39 | 4.39 | 4.61 | 7.87 | 9.29 | 0.355 | 0.636 |
| C2 Equal split | 34.84 | 45.44 | 10.60 | 10.60 | 12.50 | 21.95 | 0.231 | 0.406 |
| C3 Greedy capacity | 31.77 | 41.39 | 9.62 | 9.62 | 10.32 | 22.62 | 0.118 | -0.006 |
| C4 Greedy congestion | 34.10 | 42.62 | 8.52 | 8.66 | 11.44 | 18.33 | -0.033 | -0.345 |
| C5 Local search | 31.80 | 42.92 | 11.12 | 11.12 | 12.08 | 25.13 | 0.106 | 0.321 |
| C6 ACO | 31.86 | 40.69 | 8.83 | 8.83 | 9.96 | 20.73 | 0.291 | 0.430 |
| C7 PSO | 32.06 | 40.68 | 8.61 | 8.61 | 10.15 | 20.10 | -0.230 | -0.042 |
| C8 Static flow | 33.62 | 41.66 | 8.04 | 8.04 | 9.56 | 18.14 | 0.126 | 0.152 |
| C9 Time-expanded flow | 33.20 | 38.77 | 5.57 | 5.77 | 6.81 | 14.18 | -0.085 | -0.055 |

C0 has no solver, so it has no prediction row. Bias is `measured - predicted from run start`; positive values mean the optimizer under-predicted the completion time.

**S1 findings.**

- Every one of the nine assignment conditions reduced measured total evacuation time relative to the logit baseline. The mean reductions range from **18.61 s (29.1%)** for equal split to **25.27 s (39.5%)** for time-expanded flow, and all nine survive Holm correction at n = 10.
- The best mean is time-expanded flow at **38.77 s**, followed by PSO and ACO at about **40.7 s**; capacity-aware greedy, static flow and local search are about **41-43 s**. The confidence intervals overlap, so this study does not identify a single best optimizer. The defensible claim is that global assignment is better than the behavioural baseline here, not that one search family wins.
- The baseline is the slowest condition (**64.05 s**, SD 9.66), but it is not an exit-share outlier: all conditions, including the baseline, end near 25% per exit. The gain comes from the timing of assignment, queues and travel, not from a dramatic redistribution of final exit counts.
- Equal split is the weakest optimized condition (**45.44 s**) despite balanced counts; balancing people is not the same as balancing performance. Nearest is also weak (**43.39 s**) because it ignores queues.
- The optimizer under-predicts measured completion by **4.4-11.1 s**. Nearest gives the best absolute prediction (bias 4.39 s); local search the worst (11.12 s); time-expanded flow is the best among the search/flow methods (5.57 s). Prediction accuracy does not track measured benefit: the fastest condition is not the best-calibrated one. This is the exploratory RQ5 result and should not be over-interpreted with n = 10.
- Across-seed CV is **9.6-18.4%**. Only greedy capacity falls below the pre-set 10% descriptive stability convention (9.6%, with all runs complete); the other conditions are **10.0-18.4%**, and greedy congestion is the most variable (18.4%). Ten seeds is enough to show the ordering is not a single-run artefact; it is not enough to certify any condition as stable.
- **Coverage is partial.** The optimizer assigned **125-136 of 150 agents** per run (mean 131, 87.3%); **8-19 agents** (mean 14.6) used the logit fallback, and 2-6 produced no assignment event in the recording, which can happen when the assigned exit already matches the agent's initial target. The same fallback rule applies to every optimized condition, so the comparison is still internally consistent, but the treatment is an assignment of about 87% of the crowd rather than all 150 agents.
- The 300-agent version of S1 did not complete: 115 agents remained at the 300 s horizon. The 150-agent design is the reported primary design; the S1 baseline averages 64 s and the optimized conditions 39-45 s. This is a scope limitation, not a hidden result.



![S1 total time by condition](../analysis/S1_prelim/figures/box_total_S1_symmetric.png)

**Figure 4.1.** S1 total evacuation time by condition (complete runs, ten seeds). The logit baseline is centred near 64 s; the assignment conditions are centred near 39-45 s. Overlapping intervals mean the figure does not identify a single best optimizer.

![S1 arrival curves](../analysis/S1_prelim/figures/arrival_S1_symmetric.png)

**Figure 4.2.** S1 arrival / survival curves. The assignment conditions reach full evacuation earlier than the baseline.

![S1 density](../analysis/S1_prelim/figures/density_S1_symmetric.png)

**Figure 4.3.** S1 mean local density over time.

![S1 queue](../analysis/S1_prelim/figures/queue_S1_symmetric.png)

**Figure 4.4.** S1 total queued agents over time.

![S1 predicted versus measured](../analysis/S1_prelim/figures/predicted_vs_measured.png)

**Figure 4.5.** S1 predicted versus measured completion. The identity line is dashed; the optimizer generally under-predicts measured time.

![S1 Bland-Altman](../analysis/S1_prelim/figures/bland_altman.png)

**Figure 4.6.** S1 Bland-Altman agreement plot.

![S1 convergence](../analysis/S1_prelim/figures/convergence.png)

**Figure 4.7.** S1 convergence of the budgeted search conditions.

### **4.2 S2 results** [RESULTS]

> **Scope.** 150 agents, 30 x 20 m fixture, four exits at 1.6 / 1.1 / 0.7 / 0.4 persons/s, ten seeds, 150/150 evacuated in every cell. S2 uses the same pedestrian model, navigation layer, objective, seed list and budget as S1; only the service rates change. Source tables and figures: `docs/analysis/S2_prelim/`.

**Table 9b. S2 descriptive outcomes (complete cells, n = 10 per condition)**

| Condition | Mean total (s) | SD | Median (s) | IQR (s) | P95 (s) | CV |
|---|---:|---:|---:|---|---:|---:|
| C0 Logit baseline | 77.25 | 12.27 | 75.68 | 67.40-85.20 | 99.37 | 0.159 |
| C1 Nearest | 94.39 | 17.77 | 94.05 | 89.50-109.57 | 118.87 | 0.188 |
| C2 Equal split | 110.60 | 31.29 | 98.05 | 95.93-100.67 | 176.40 | 0.283 |
| C3 Greedy capacity | 52.51 | 5.06 | 52.20 | 48.80-56.83 | 60.57 | 0.096 |
| C4 Greedy congestion | 54.97 | 9.85 | 53.73 | 47.10-62.67 | 75.07 | 0.179 |
| C5 Local search | 53.12 | 7.30 | 52.03 | 47.67-54.47 | 71.43 | 0.138 |
| C6 ACO | 52.55 | 7.14 | 49.78 | 46.80-59.80 | 64.53 | 0.136 |
| C7 PSO | 55.18 | 5.73 | 54.17 | 50.13-56.53 | 65.53 | 0.104 |
| C8 Static flow | 56.50 | 8.21 | 53.45 | 50.57-64.43 | 70.60 | 0.145 |
| C9 Time-expanded flow | 55.86 | 7.60 | 55.57 | 48.53-64.30 | 66.47 | 0.136 |

**Table 10b. S2 primary inferential result**

| Comparison | Test | Statistic | df | p | Effect size | Decision |
|---|---|---:|---:|---:|---|---|
| S2: ten conditions, total time | Friedman | chi2 = 58.233 | 9 | 2.933e-09 | Kendall W = 0.647 | Reject H0 |

The S2 between-seed variance is larger than in S1. The minimum detectable difference for the nine C0 contrasts ranges from **10.7 s** (PSO) to **33.2 s** (equal split), and the observed nearest-exit difference (17.14 s) is below its 24.2 s MDE. This is why the nearest contrast does not survive Holm correction even though its raw difference is large.

**Table 11b. S2 pre-specified contrasts against C0**

| Condition | Mean difference (s) | % difference | 95% CI | Holm p | Effect size (d) |
|---|---:|---:|---|---:|---:|
| C5 Local search | -24.13 | -31.24 | -30.56 to -17.40 | 0.0006423 | -2.179 |
| C7 PSO | -22.07 | -28.57 | -28.55 to -15.81 | 0.0009101 | -2.050 |
| C9 Time-expanded flow | -21.39 | -27.69 | -28.51 to -15.17 | 0.001519 | -1.880 |
| C3 Greedy capacity | -24.74 | -32.03 | -32.75 to -16.55 | 0.001906 | -1.783 |
| C6 ACO | -24.70 | -31.97 | -33.56 to -15.58 | 0.002986 | -1.631 |
| C2 Equal split | +33.35 | +43.18 | 17.04 to 57.35 | 0.007812 | +1.000 |
| C8 Static flow | -20.75 | -26.87 | -30.41 to -11.06 | 0.00945 | -1.262 |
| C4 Greedy congestion | -22.28 | -28.85 | -29.78 to -11.71 | 0.00945 | -0.964 |
| C1 Nearest | +17.14 | +22.19 | 2.13 to 30.76 | 0.05278 | +0.705 |

Eight of the nine contrasts survive Holm correction. Equal split is significantly **worse** than the baseline; nearest is descriptively worse but not significant after correction.

**Table 12b. S2 predicted-versus-measured error (optimized conditions)**

| Condition | Predicted mean (s) | Measured mean (s) | Bias (s) | MAE (s) | RMSE (s) | MAPE (%) | Pearson | Spearman |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| C1 Nearest | 75.83 | 94.39 | 18.56 | 18.56 | 22.99 | 18.34 | 0.599 | 0.358 |
| C2 Equal split | 92.08 | 110.60 | 18.53 | 20.05 | 34.98 | 13.95 | 0.037 | -0.139 |
| C3 Greedy capacity | 39.63 | 52.51 | 12.87 | 12.87 | 13.70 | 23.90 | 0.339 | 0.236 |
| C4 Greedy congestion | 42.01 | 54.97 | 12.96 | 12.96 | 15.86 | 21.60 | 0.208 | 0.273 |
| C5 Local search | 39.55 | 53.12 | 13.57 | 13.57 | 15.26 | 24.47 | -0.041 | -0.055 |
| C6 ACO | 39.67 | 52.55 | 12.88 | 12.88 | 14.64 | 23.30 | -0.348 | -0.370 |
| C7 PSO | 39.70 | 55.18 | 15.49 | 15.49 | 16.43 | 27.40 | -0.108 | 0.079 |
| C8 Static flow | 41.72 | 56.50 | 14.78 | 14.78 | 16.56 | 24.91 | 0.292 | 0.152 |
| C9 Time-expanded flow | 42.11 | 55.86 | 13.75 | 13.75 | 15.19 | 23.56 | 0.562 | 0.442 |

C0 has no solver and no prediction row. Bias is `measured - predicted from run start`; positive values mean the optimizer under-predicted the completion time.

![S2 total time by condition](../analysis/S2_prelim/figures/box_total_S2_asymmetric.png)

**Figure 4.8.** S2 total evacuation time by condition (complete runs, ten seeds). Capacity-aware and search conditions cluster near 52-55 s; nearest and equal split sit above the baseline.

![S2 arrival curves](../analysis/S2_prelim/figures/arrival_S2_asymmetric.png)

**Figure 4.9.** S2 arrival / survival curves. The capacity-aware conditions empty the fixture earlier; the equal-split curve has a long tail.

![S2 exit shares](../analysis/S2_prelim/figures/exit_shares_S2_asymmetric.png)

**Figure 4.10.** S2 exit shares. Capacity-aware conditions send about 40% of the crowd to the 1.6 persons/s exit and about 11% to the 0.4 persons/s exit; nearest and equal split do not track the service rates.

![S2 density](../analysis/S2_prelim/figures/density_S2_asymmetric.png)

**Figure 4.11.** S2 mean local density over time.

![S2 queue](../analysis/S2_prelim/figures/queue_S2_asymmetric.png)

**Figure 4.12.** S2 total queued agents over time.

![S2 predicted versus measured](../analysis/S2_prelim/figures/predicted_vs_measured.png)

**Figure 4.13.** S2 predicted versus measured completion. The identity line is dashed; the under-prediction is larger than in S1.

![S2 Bland-Altman](../analysis/S2_prelim/figures/bland_altman.png)

**Figure 4.14.** S2 Bland-Altman agreement plot.

![S2 convergence](../analysis/S2_prelim/figures/convergence.png)

**Figure 4.15.** S2 convergence of the budgeted search conditions.

**S2 findings.**

- The Friedman test rejects the null of no difference: **chi2 = 58.233**, df = 9, **p = 2.933e-09**, Kendall's W = 0.647. The effect is stronger than in S1, where W = 0.325.
- Capacity-aware assignment is clearly better than the baseline: greedy capacity **52.51 s** (-24.74 s, -32.0%), ACO **52.55 s** (-32.0%), local search **53.12 s** (-31.2%), and greedy congestion **54.97 s** (-28.9%). The four means are within 2.5 s of each other and their intervals overlap.
- The flow models remain better than the baseline: time-expanded flow **55.86 s** (-27.7%) and static flow **56.50 s** (-26.9%). They are no longer the best mean, which is a reversal of the S1 ordering.
- **Nearest exit and equal split fail under asymmetric capacity.** Nearest averages **94.39 s** (+17.14 s, +22.2%) and equal split **110.60 s** (+33.35 s, +43.2%). Equal split is significantly worse after Holm; nearest is descriptively worse but its Holm p is 0.0528 and its difference is below the 24.2 s MDE.
- The failure is visible in the exit shares. Capacity-aware conditions send **39.5-41.3%** of agents to E1 (1.6 persons/s) and **11.1-11.9%** to E4 (0.4 persons/s), close to the capacity ratio. Nearest sends 29.6/25.8/24.3/19.6% and equal split 26.1/26.8/23.3/23.1%, so both overuse the slow exits.
- Prediction bias grows with the service-rate spread: the optimizer under-predicts by **12.87-18.56 s**, compared with 4.39-11.12 s in S1. The largest biases are nearest and equal split, the two conditions whose measured outcome diverges most from the model.
- Across-seed CV is **9.6-28.3%**. Capacity-aware greedy is again the most stable (9.6%); equal split is the least (28.3%), and nearest is 18.8%. Only capacity-aware greedy meets the pre-set 10% descriptive stability convention.

### **4.3 Summary of Key Findings**

The primary experiment has two blocks. S1 holds the service rate equal at 1.2 persons/s; S2 makes it asymmetric at 1.6/1.1/0.7/0.4 persons/s. Everything else is fixed: 150 agents, the same fixture, pedestrian model, navigation layer, objective, seed list and budget. The two blocks therefore test whether the assignment ranking depends on how unequally exit capacity is distributed.

**Table 9. Cross-scenario total evacuation time**

| Condition | S1 mean (SD) | S1 change vs C0 | S2 mean (SD) | S2 change vs C0 |
|---|---:|---:|---:|---:|
| C0 Logit baseline | 64.05 (9.66) | - | 77.25 (12.27) | - |
| C1 Nearest | 43.39 (7.21) | -20.65 (-32.2%) | 94.39 (17.77) | +17.14 (+22.2%) |
| C2 Equal split | 45.44 (7.08) | -18.61 (-29.1%) | 110.60 (31.29) | +33.35 (+43.2%) |
| C3 Greedy capacity | 41.39 (3.96) | -22.65 (-35.4%) | 52.51 (5.06) | -24.74 (-32.0%) |
| C4 Greedy congestion | 42.62 (7.83) | -21.43 (-33.5%) | 54.97 (9.85) | -22.28 (-28.8%) |
| C5 Local search | 42.92 (4.98) | -21.13 (-33.0%) | 53.12 (7.30) | -24.13 (-31.2%) |
| C6 ACO | 40.69 (4.99) | -23.36 (-36.5%) | 52.55 (7.14) | -24.70 (-32.0%) |
| C7 PSO | 40.68 (5.43) | -23.37 (-36.5%) | 55.18 (5.73) | -22.07 (-28.6%) |
| C8 Static flow | 41.66 (5.44) | -22.39 (-35.0%) | 56.50 (8.21) | -20.75 (-26.9%) |
| C9 Time-expanded flow | 38.77 (3.87) | -25.27 (-39.5%) | 55.86 (7.60) | -21.39 (-27.7%) |

**Table 10. Primary inferential results**

| Comparison | Test | Statistic | df | p | Effect size | Decision |
|---|---|---:|---:|---:|---|---|
| S1: ten conditions, total time | Friedman | chi2 = 29.280 | 9 | 0.000581 | Kendall W = 0.325 | Reject H0 |
| S2: ten conditions, total time | Friedman | chi2 = 58.233 | 9 | 2.933e-09 | Kendall W = 0.647 | Reject H0 |

**Table 13. Coverage and solve count (single-solve S1/S2)**

| Scenario | Condition set | Assigned fraction | Adopted | Logit fallback | Commitment skipped | Hysteresis held | Solves | First / last assignment (s) |
|---|---|---:|---:|---:|---:|---:|---:|---|
| S1 | C1-C9 | 0.873 | 0.0 | 14.6 | 0.0 | 0.0 | 1 | 0.24 / 37-41 |
| S2 | C1-C9 | 0.873 | 0.0 | 14.6 | 0.0 | 0.0 | 1 | 0.25 / 48-110 |
| S1/S2 | C0 | 0.000 | 0.0 | - | 0.0 | 0.0 | 0 | no assignment |

The coverage block is nearly identical across conditions because cohort construction and the fallback rule are condition-independent. The optimizer assigned about 131 of 150 agents per run; 14-15 used the logit fallback and 2-6 produced no assignment event. In a single-solve run the hysteresis and re-solve counters are necessarily zero.

**Cross-scenario findings.**

- **Capacity-aware assignment is robust.** C3 greedy capacity, C6 ACO, C5 local search and C4 greedy congestion beat the baseline in both blocks, by 28.8-36.5%. C3 and C6 are the most consistent: C3 improves by 35.4% in S1 and 32.0% in S2; C6 by 36.5% and 32.0%.
- **The simple rules are not robust.** Nearest is 32.2% faster than the baseline in S1 but 22.2% slower in S2; equal split is 29.1% faster in S1 but 43.2% slower in S2. This is the clearest interaction in the study. Distance-only and count-only rules work when every door is equally fast; when capacity is unequal, they send too many agents to slow exits and can do worse than unassisted logit behaviour.
- **The flow models are robust but no longer best.** Time-expanded flow is the best mean in S1 (38.77 s, -39.5%) but fourth in S2 (55.86 s, -27.7%); static flow shows the same pattern. They remain better than the baseline in both blocks, at a much lower solver time than the budgeted search conditions.
- **There is no single best optimizer.** The best mean is time-expanded flow in S1 and greedy capacity in S2. Within each block the top intervals overlap, and the between-block ranking changes. The defensible claim is that capacity-aware assignment is better than the behavioural baseline, not that one algorithm family is universally best.
- **Statistical strength differs by block.** All nine S1 contrasts survive Holm correction. In S2, eight of nine do; nearest is not significant after correction (Holm p = 0.0528) and its observed difference is below its 24.2 s MDE. The S2 block has larger between-seed variance, so its MDE is 10.7-33.2 s rather than S1's 7.04 s.
- **Prediction error grows with capacity asymmetry.** The optimizer under-predicts by 4.39-11.12 s in S1 and 12.87-18.56 s in S2. The largest S2 biases are nearest (18.56 s) and equal split (18.53 s), the conditions whose measured outcome diverges most from the model. A method can look acceptable on its own predicted cost while producing a poor measured evacuation.
- **Contact and stability are secondary and descriptive.** Capacity-aware greedy is the only condition below the 10% CV convention in both blocks (9.6% in each); equal split is the least stable in S2 (28.3%). Contact force remains sparse and condition-dependent and is not used as a safety ranking.

### **4.4 Discussion and Interpretation of Results** [RESULTS]

**1. Assignment versus the behavioural baseline.** In S1, every optimized condition reduced measured total time relative to the logit control, by 18.61 s (29.1%) to 25.27 s (39.5%). In S2, the same is true only for the capacity-aware and search conditions, which reduce total time by 20.75-24.74 s (26.9-32.0%); the two simple controls become slower than the baseline. The combined result is narrower than "assignment always helps": assignment helps when the rule pricing the exits matches the capacity structure of the fixture. The baseline is not an artificially weak control. Its final exit shares track capacity reasonably well in S2 (36.9/28.3/20.0/14.1%), so the capacity-aware gain comes from assigning earlier and more decisively, not from the baseline ignoring capacity completely.

**2. The capacity interaction is the main finding.** Nearest exit and equal split reverse sign between the two blocks. Nearest is 32.2% faster than the baseline in S1 but 22.2% slower in S2; equal split is 29.1% faster in S1 but 43.2% slower in S2. The exit shares explain the reversal. In S2, capacity-aware conditions send 39.5-41.3% of agents to the 1.6 persons/s exit and 11.1-11.9% to the 0.4 persons/s exit, close to the capacity ratio. Nearest sends 29.6/25.8/24.3/19.6% and equal split 26.1/26.8/23.3/23.1%, so both overuse the slow exits. When every door is equally fast, shortest distance is a reasonable proxy; when the rates differ by a factor of four, it is not. This is a direct, measured demonstration of why the assignment problem cannot be reduced to distance or to headcount.

**3. Capacity-aware rules and search methods.** The capacity-aware family is the robust group. Greedy capacity averages 41.39 s in S1 and 52.51 s in S2; ACO 40.69 s and 52.55 s; local search 42.92 s and 53.12 s; greedy congestion 42.62 s and 54.97 s. Within each block their intervals overlap, so the study does not separate them. The hybrid structure matters for interpretation: ACO and PSO are seeded by a local search from the congestion-aware greedy assignment, and much of the cost reduction is present before the metaheuristic phase. ACO and PSO used 1730-2025 ms of the 2000 ms budget, while greedy capacity used about 150 ms and local search about 1000-1040 ms. In S2, PSO (55.18 s) is slower than greedy capacity (52.51 s) and ACO (52.55 s) despite using the full budget, so the extra search is not buying a measured gain.

**4. Network-flow relaxations.** The flow models are the clearest example of a ranking that depends on the scenario. Time-expanded flow is the best mean in S1 (38.77 s, -39.5%) but fourth in S2 (55.86 s, -27.7%); static flow moves from 41.66 s to 56.50 s. Both remain better than the baseline in both blocks. They also solve in 101-261 ms, far below the 2 s search budget. Splitting and rounding a relaxed flow solution therefore did not prevent a competitive measured outcome; what changed between blocks is how much the rounding and the time bins could exploit the unequal service rates. The engineering reading is that a fast network model is a strong baseline for the assignment layer, not that it dominates every scenario.

**5. Predicted versus measured completion.** The optimizer under-predicted measured completion in every optimized condition: by 4.39-11.12 s in S1 and 12.87-18.56 s in S2. The larger S2 bias is expected because the model's queue and travel estimates are squeezed harder when one exit is four times slower than another. Prediction accuracy behaves differently across blocks. In S1 the rank correlation between predicted and measured means is weak (*r<sub>s</sub>* = 0.52, *p* = .15); in S2 it is strong (*r<sub>s</sub>* = 0.87, *p* = .0025; Pearson *r* = 0.999) because the model correctly anticipates that nearest and equal split will be much slower. The model ranks the direction under asymmetric capacity but still under-predicts the magnitude. In S2 the correlation between measured benefit and absolute bias is strong (*r* = 0.92, *p* = .0004): the conditions that do worst are also the ones the model under-predicts most. In S1 that relation is weak (*r* = -0.36, *p* = .34). With nine conditions these correlations are descriptive, but the contrast is consistent with the exit-share evidence.

**6. Density, queue behaviour, and contact exposure.** In S1, peak local density ranges from 1.72 to 2.32 persons/m² and mean density from 0.33 to 0.61; nearest has the highest mean density and the longest queues. In S2 the pattern is sharper: nearest and equal split have mean densities of 0.573 and 0.547 persons/m², against 0.38-0.44 for the capacity-aware conditions. Maximum exit wait is 17.1 s for the baseline, 18.2 s for nearest and 18.5 s for equal split, but 10.2-13.9 s for the capacity-aware conditions: capacity-aware assignment does not eliminate queueing, but it shortens the worst wait. Contact force remains sparse and condition-dependent (baseline about 2.11 kN, nearest 0.24 kN, capacity-aware 0.56-1.92 kN). Lower total time did not imply lower contact exposure, and nearest's low contact count did not make it a good assignment. These are simulation diagnostics, not safety rankings.

**7. Scale replication.** The S3 scale scenario was dropped after the 300-agent density pilot failed to complete. No claim is made about 600-agent behaviour, late-spawn coverage, or whether the ranking survives at a larger population. This is a scope decision, reported as an omission rather than as a null result.

**8. Re-solving after disruption.** The S4 disruption scenario was dropped with S3. No claim is made about whether continuous re-solving reduces the effect of a disabled exit, or whether assignment churn increases. The study reports only the single-solve policy.

**9. What is statistically supported.** Both Friedman tests reject the null of no difference: S1 chi-square(9) = 29.280, p = .000581, W = 0.325; S2 chi-square(9) = 58.233, p = 2.9e-09, W = 0.647. All nine S1 contrasts survive Holm correction. In S2, eight of nine do; nearest is not significant after correction (Holm p = .0528) and its 17.14 s difference is below its 24.2 s MDE. Because the optimized conditions' confidence intervals overlap within each block, and because the best condition changes between blocks, the supported claim is that **capacity-aware assignment outperforms the behavioural baseline**, not that a particular algorithm is best. The 45 pairwise comparisons remain exploratory.

**10. Prediction error and measured benefit.** The S1 and S2 results point in different directions on this question, and both are reported. In S1 the optimizer's error does not track measured benefit: nearest is the best calibrated condition but not the fastest, and time-expanded flow is both the fastest and reasonably calibrated. In S2 the model ranks the conditions correctly but under-predicts the slow ones most, so the error is largest exactly where the assignment is worst. This is the failure mode the predicted-versus-measured analysis was designed to expose: a method can look acceptable on its own predicted cost while producing a poor measured evacuation, and the gap can grow when the environment is more unequal.

**11. Single-solve enforcement and coverage.** In both blocks, `solver_solves` is exactly 1 for every C1-C9 run and 0 for every C0 run. The first assignment is applied at about 0.24-0.26 s of simulation time, before meaningful movement, and no periodic or triggered re-solve occurs. Coverage is partial: the optimizer assigned 125-136 of 150 agents (mean 131, 87.3%), 8-19 used the logit fallback, and 2-6 produced no assignment event. Route changes are generally lower in the optimized conditions (about 900-1060 in S2 and 670-800 in S1, except nearest), and route switches fall from about 38 in the S1 baseline and 68 in the S2 baseline to 11-17. The treatment is therefore the first assignment for about 87% of the crowd, not a sequence of reassignments.

**12. Scope of the interpretation.** The results are conditional on one simulator, one fixture family, one objective preset, 150 agents, ten seeds, and modelled exit rates. They do not establish real-building validity, route-level optimization, hazard-aware behaviour, or a general ranking of algorithm families. Within those limits, the two-block comparison is internally consistent and identifies a specific, useful interaction: capacity-aware assignment is robust to unequal service rates, while distance-only and count-only assignment is not.

### **4.5 Limitations of the Results** [RESULTS]

The limitations below are properties of the design, not caveats added after the results were seen.

1. **One fixture and one population density.** S1 and S2 use a single 30 x 20 m voxel fixture with four exits and 150 agents (0.25 persons/m²). The 300-agent cell (0.5 persons/m²) did not complete: agents remained above the exit triggers at the 300 s horizon. The reported design therefore cannot describe behaviour at the higher density, and it does not cover a second map family, corridor geometry, stairs, or a real building. The 150-agent result is a controlled comparison, not a capacity claim for the fixture.
2. **Ten seeds and a descriptive minimum detectable difference.** Each condition has ten runs. For a paired contrast at α = .05 and power = .80, the minimum detectable difference is approximately **7.04 s** in S1 and **10.7-33.2 s** in S2, where between-seed variance is larger. The smallest attainable exact two-sided Wilcoxon p for ten pairs is **0.00195**. The nine-test family threshold is attainable, but the 45-pairwise set is not; pairwise results beyond the nine C0 contrasts are exploratory. The nearest contrast in S2 illustrates the consequence: its 17.14 s difference is larger than the S1 MDE but below its own 24.2 s MDE, and it does not survive Holm correction. A non-significant difference is reported as inconclusive, not as evidence of equivalence.
3. **No same-seed repeat block and no budget sensitivity block.** The study did not run the planned same-seed repeats or the 250 ms budget check. It therefore cannot separate scheduling variance from seed variance, and it cannot show how sensitive C5-C7 are to the solver budget. The across-seed coefficient of variation is reported instead, but it mixes both sources.
4. **C0 is a behavioural baseline, not a fixed rule.** The logit control includes choice noise, so its across-seed variance is not directly comparable to a deterministic assignment. C0 is reported separately for this reason. The comparison answers whether assignment methods beat this baseline in this simulator; it does not estimate a human population's exit-choice distribution.
5. **The movement and capacity models are not calibrated to a building.** The Social Force constants are taken from the literature and engineering choices, and the exit service rates are modelled constraints rather than measured door flows. No drill, video, or door-flow calibration was performed. Contact force is a diagnostic of the model, not an injury prediction. Hazard coupling (fire, smoke, gas) is absent from both the simulator experiment and the objective.
6. **The decision space is exits only, and coverage is partial.** The optimizer assigns agents or cohorts to exits; it does not choose corridors, waypoints, signage, or routes. Navigation is held constant as weighted A*. In both blocks the assignment covered about **87% of agents** (125-136 of 150); 8-19 used the logit fallback and 2-6 produced no assignment event. The cohort grid is 4 m with a cap of 60, and the search budget is 2000 ms; a different granularity or budget could change the ranking. Each algorithm family is represented by one implementation with fixed hyperparameters, so the study compares these configurations, not every possible variant.
7. **The predicted outcome is a plan estimate.** The optimizer under-predicted measured completion by **4.4-11.1 s** in S1 and **12.9-18.6 s** in S2, depending on condition. The prediction error combines solve-time estimation and pre-movement timing, and it is reported rather than treated as measurement error to be removed. In S1 prediction accuracy did not track measured benefit; in S2 it ranked the conditions correctly but under-predicted the slow ones most. The optimizer's own cost therefore cannot be used as a substitute for the measured result in either block.
8. **Computational times are hardware-dependent.** Solver and pipeline times were recorded on one machine and are not portable across hardware. The 2000 ms budget makes the search conditions sensitive to wall-clock speed; the reported effort is the actual effort on this machine, not a hardware-independent guarantee.
9. **S2 is a capacity manipulation, not an independent replication.** S2 changes the exit service rates but keeps the fixture, pedestrian model, navigation layer, objective, seeds, and budget. The sign reversal of nearest and equal split supports a capacity-interaction interpretation, but two capacity configurations cannot establish a dose-response law. Agreement between the capacity-aware results in S1 and S2 supports internal consistency; it does not establish external validity. S3 (scale) and S4 (disruption) were dropped, so no claim is made about late-spawn coverage or re-solving after an exit failure.

---

# **CHAPTER 5 — RECOMMENDATIONS** {#recommendations}

The recommendations below follow from the completed S1 and S2 comparison, the reviewed literature, and the implemented system. They are stated as design and reporting guidance, not as general laws: each is tied to the evidence in Chapter 4 and to the scope limits in Section 4.5.

1. **Report assignment methods as a family, not a winner.** Compare baselines, greedy, local search, metaheuristics, and flow models under the same objective; use a common wall-clock limit for budgeted methods and report actual effort. Do not report a metaheuristic against only a nearest-exit baseline.
2. **Report hybrids honestly.** If ACO or PSO is used, report the seed cost and the final cost separately, and state that the seed supplies part of the result.
3. **Keep the exact and local references.** Use exhaustive search on small instances and local search on large instances so that a metaheuristic result has a reference.
4. **Treat predicted cost as a plan estimate.** Always report the measured outcome and the prediction error; never label a predicted makespan as a measurement.
5. **Configure exits deliberately.** Use finite service rates when queue-aware assignment is being tested, and state that the rates are modelled constraints, not door geometry.
6. **Extend the decision space only with evidence.** Corridor-level or route-level optimization requires a route model (waypoint routes or painted navigation costs) and a validated measurement of the benefit. Do not claim route optimization while the optimizer chooses only exits.
7. **Add hazard coupling only after the assignment loop is validated.** The simulator has separate gas/smoke/heat systems, but they are not in the optimizer's cost model; coupling them is future work.
8. **Automate the experiment.** A batch runner, a tidy export, and an analysis script are required to make a ten-condition, ten-seed study reproducible. These are engineering prerequisites, not optional conveniences.
9. **Validate externally when possible.** A bottleneck or door-flow calibration against published specific-flow data would strengthen the model; without it, keep the claims simulation-relative.
10. **Pre-register the comparison family and the data freeze.** State the nine C0 contrasts, the seed list, the MDE method, and the dataset hash before analysis; report all deviations.
11. **Archive the design and data.** Keep the manifest, tidy tables, analysis script, and build/hardware fingerprint with the manuscript so the comparison can be reproduced.
12. **Report coverage and solve count.** In any re-solve condition, report what fraction of agents were actually governed by the optimizer and how many solves occurred; otherwise the treatment is not auditable.

**Evidence check against the primary comparison.**

| Recommendation | S1 evidence | Status |
|---|---|---|
| 1. Report assignment methods as a family, not a winner | S1 best mean is time-expanded flow, S2 best is greedy capacity; intervals overlap within each block and the ranking changes between blocks | Supported |
| 2. Report hybrids honestly | ACO/PSO are seeded by local search; in S2 PSO uses the full budget but is slower than greedy capacity and ACO | Supported; report seed cost |
| 3. Keep exact and local references | Local search is the practical reference at 150 agents; exhaustive remains small-instance only | Supported |
| 4. Treat predicted cost as a plan estimate | Bias is +4.4 to +11.1 s in S1 and +12.9 to +18.6 s in S2; the optimizer under-predicts measured time | Supported |
| 5. Configure exits deliberately | Under equal rates the optimized conditions win; under unequal rates nearest and equal split are slower than the baseline | Supported |
| 6. Extend the decision space only with evidence | The study remains exit-only; no route-level claim | Supported |
| 7. Add hazard coupling after the loop is validated | Gas/smoke/fire are not in the objective or experiment | Pending (future work) |
| 8. Automate the experiment | Manifest runner, tidy export, analysis script and the 200-cell batch are automated | Supported |
| 9. Validate externally when possible | No drill or door-flow calibration | Pending; state the limitation |
| 10. Pre-register the comparison family and data freeze | Nine C0 contrasts, ten seeds, Holm correction, frozen manifest | Supported |
| 11. Archive the design and data | S1 and S2 tidy data, figures and summaries are archived under `docs/analysis/` | Supported |
| 12. Report coverage and solve count | Both blocks are single-solve; C0 has 0 solves and optimized conditions have 1; coverage is 87.3% with a logit fallback | Supported |

The table reports both blocks. The S1 and S2 inferential results are in Tables 10 and 10b; the cross-scenario means are in Table 9.

### **Data Availability** [REVISED]

The experiment manifest, scenario fixtures, tidy exports (`runs.csv`, `agents.csv`, `exits.csv`, `solves.csv`, `convergence.csv`), analysis script, and build/hardware fingerprint are archived with the manuscript. The multi-megabyte per-agent `routes.csv` and the raw `recording.jsonl` files are retained in the experiment archive rather than duplicated in the manuscript repository. The archive contains simulated agents only and no personal data.

**Data freeze.** Manifest `experiments/assignment_150_v1.json` SHA-256 `185b0210e7c5066e75cdc0007216d149785a5dfece070f5bcaadda68fed613a8`; S1 combined `runs.csv` SHA-256 `6cf4054cfe7605136d908c040d556e2333e24ebdc434abb9127c275713dd4c6c`; S2 combined `runs.csv` SHA-256 `31839a7998589c5f0240561f2dd08d775e9184dcbfae1b43720770b7fac2f1b5`. The archive of record is `docs/analysis/S1_prelim/` and `docs/analysis/S2_prelim/` in the manuscript repository.

**Build and environment.** Build `1.0.0`, tag `experiment-v1.3` (commit `95b2e3c`), Godot `4.7.2-stable (steam)`, Windows 11 Pro `10.0.26300`, Intel Core i7-13650HX (14 cores / 20 threads), 15.7 GB RAM, NVIDIA GeForce RTX 5060 Laptop GPU. Analysis: Python 3.14, pandas 3.0.5, SciPy 1.18.1, Matplotlib 3.11.2.

---

# **REFERENCES** {#references} [REVISED]

Abdelghany, A. F., Abdelghany, K. F., Mahmassani, H. S., & Alhalabi, W. S. (2014). Modeling framework for optimal evacuation of large-scale crowded pedestrian facilities. *European Journal of Operational Research, 237*(3), 1105–1118. https://doi.org/10.1016/j.ejor.2014.02.054

Ahuja, R. K., Magnanti, T. L., & Orlin, J. B. (1993). *Network flows: Theory, algorithms, and applications*. Prentice Hall.

Bland, J. M., & Altman, D. G. (1986). Statistical methods for assessing agreement between two methods of clinical measurement. *The Lancet, 327*(8476), 307–310. https://doi.org/10.1016/S0140-6736(86)90837-8

Bosina, E., & Weidmann, U. (2016). Estimating pedestrian speed using aggregated literature data. *Physica A: Statistical Mechanics and its Applications, 471*, 1022–1036. https://doi.org/10.1016/j.physa.2016.09.044

Chen, X. W., & Zhan, F. B. (2008). Agent-based modelling and simulation of urban evacuation: Relative effectiveness of simultaneous and staged evacuation strategies. *Journal of the Operational Research Society, 59*(1), 25–33. https://doi.org/10.1057/palgrave.jors.2602321

Clerc, M., & Kennedy, J. (2002). The particle swarm—explosion, stability, and convergence in a multidimensional complex space. *IEEE Transactions on Evolutionary Computation, 6*(1), 58–73. https://doi.org/10.1109/4235.985692

Cohen, J. (1988). *Statistical power analysis for the behavioral sciences* (2nd ed.). Lawrence Erlbaum.

Cuesta, A., Ronchi, E., Gwynne, S. M. V., Kinsey, M. J., Hunt, A. L. E., & Alvear, D. (2017). School egress data: Comparing the configuration and validation of five egress modelling tools. *Fire and Materials, 41*(5), 535–554. https://doi.org/10.1002/fam.2405

Daamen, W., & Hoogendoorn, S. P. (2012). Emergency door capacity: Influence of door width, population composition and stress level. *Fire Technology, 48*(1), 55–71. https://doi.org/10.1007/s10694-010-0202-9

Dijkstra, E. W. (1959). A note on two problems in connexion with graphs. *Numerische Mathematik, 1*, 269–271. https://doi.org/10.1007/BF01386390

Dorigo, M., & Gambardella, L. M. (1997). Ant colony system: A cooperative learning approach to the traveling salesman problem. *IEEE Transactions on Evolutionary Computation, 1*(1), 53–66. https://doi.org/10.1109/4235.585892

Duives, D. C., Daamen, W., & Hoogendoorn, S. P. (2013). State-of-the-art crowd motion simulation models. *Transportation Research Part C: Emerging Technologies, 37*, 193–209. https://doi.org/10.1016/j.trc.2013.02.005

Efron, B., & Tibshirani, R. J. (1993). *An introduction to the bootstrap*. Chapman & Hall.

Ford, L. R., Jr., & Fulkerson, D. R. (1958). Constructing maximal dynamic flows from static flows. *Operations Research, 6*(3), 419–433. https://doi.org/10.1287/opre.6.3.419

Forssberg, M., Kjellström, J., Frantzich, H., Mossberg, A., & Nilsson, D. (2019). The variation of pre-movement time in building evacuation. *Fire Technology*. https://doi.org/10.1007/s10694-019-00881-1

Fruin, J. J. (1971). *Pedestrian planning and design*. Metropolitan Association of Urban Designers and Environmental Planners.

Fu, Y., Shi, W., Zeng, Y., Zhang, H., Liu, X., & Liu, Y. (2021). Simulation study on pedestrian evacuation optimization in a multi-exit building. *Journal of Physics: Conference Series, 1780*(1), Article 012024. https://doi.org/10.1088/1742-6596/1780/1/012024

Friedman, M. (1937). The use of ranks to avoid the assumption of normality implicit in the analysis of variance. *Journal of the American Statistical Association, 32*(200), 675–701. https://doi.org/10.1080/01621459.1937.10503522

Godot Engine. (2026). *Godot Engine* (Version 4.7.2) [Computer software]. https://godotengine.org

Greenhouse, S. W., & Geisser, S. (1959). On methods in the analysis of profile data. *Psychometrika, 24*(2), 95–112. https://doi.org/10.1007/BF02289823

Guo, R.-Y. (2018). Potential-based dynamic pedestrian flow assignment. *Transportation Research Part C: Emerging Technologies, 91*, 263–275. https://doi.org/10.1016/j.trc.2018.04.011

Haghani, M., & Sarvi, M. (2016). Human exit choice in crowded built environments: Investigating underlying behavioural differences between normal egress and emergency evacuations. *Fire Safety Journal, 85*, 1–9. https://doi.org/10.1016/j.firesaf.2016.07.003

Hao, Y., Zhang, B., Shao, C., & Xing, Y. (2014). Exit selection strategy in pedestrian evacuation simulation with multi-exits. *Chinese Physics B, 23*(5), Article 050512. https://doi.org/10.1088/1674-1056/23/5/050512

Hart, P. E., Nilsson, N. J., & Raphael, B. (1968). A formal basis for the heuristic determination of minimum cost paths. *IEEE Transactions on Systems Science and Cybernetics, 4*(2), 100–107. https://doi.org/10.1109/TSSC.1968.300136

Helbing, D., Buzna, L., Johansson, A., & Werner, T. (2005). Self-organized pedestrian crowd dynamics: Experiments, simulations, and design solutions. *Transportation Science, 39*(1), 1–24. https://doi.org/10.1287/trsc.1040.0108

Helbing, D., Johansson, A., & Al-Abideen, H. Z. (2007). Dynamics of crowd disasters: An empirical study. *Physical Review E, 75*, 046109. https://doi.org/10.1103/PhysRevE.75.046109

Helbing, D., Farkas, I., & Vicsek, T. (2000). Simulating dynamical features of escape panic. *Nature, 407*, 487–490. https://doi.org/10.1038/35035023

Helbing, D., & Molnár, P. (1995). Social force model for pedestrian dynamics. *Physical Review E, 51*(5), 4282–4286. https://doi.org/10.1103/PhysRevE.51.4282

Holm, S. (1979). A simple sequentially rejective multiple test procedure. *Scandinavian Journal of Statistics, 6*(2), 65–70.

Hoppe, B., & Tardos, É. (2000). The quickest transshipment problem. *Mathematics of Operations Research, 25*(1), 36–62. https://doi.org/10.1287/moor.25.1.36.15211

Hoos, H. H., & Stützle, T. (2004). *Stochastic local search: Foundations and applications*. Morgan Kaufmann.

Hoogendoorn, S. P., & Daamen, W. (2005). Pedestrian behavior at bottlenecks. *Transportation Science, 39*(2), 147–159. https://doi.org/10.1287/trsc.1040.0102

Ishida, T., & Miki, H. (2026). Development of an evacuation route optimization method in anticipation of natural disasters. In L. Barolli, E. G. M. Petrakis, & F. Hussain (Eds.), *Advances in Internet, Data & Web Technologies* (Lecture Notes on Data Engineering and Communications Technologies, Vol. 290, pp. 231–240). Springer. https://doi.org/10.1007/978-3-032-22795-9_21

Kennedy, J., & Eberhart, R. (1995). Particle swarm optimization. In *Proceedings of ICNN'95 — International Conference on Neural Networks* (Vol. 4, pp. 1942–1948). IEEE. https://doi.org/10.1109/ICNN.1995.488968

Kendall, D. G. (1953). Stochastic processes occurring in the theory of queues and their analysis by the method of the imbedded Markov chain. *The Annals of Mathematical Statistics, 24*(3), 338–354. https://doi.org/10.1214/aoms/1177728975

Koo, J., Kim, Y. S., Kim, B.-I., & Christensen, K. (2013). A comparative study of evacuation strategies for people with disabilities in high-rise building evacuation. *Expert Systems with Applications, 40*(2), 408–417. https://doi.org/10.1016/j.eswa.2012.07.017

Kretz, T., Grünebohm, A., & Schreckenberg, M. (2006). Experimental study of pedestrian flow through a bottleneck. *Journal of Statistical Mechanics: Theory and Experiment, 2006*(10), P10014. https://doi.org/10.1088/1742-5468/2006/10/P10014

Kurdi, H. A., Al-Megren, S., Althunyan, R., & Almulifi, A. (2018). Effect of exit placement on evacuation plans. *European Journal of Operational Research, 269*(2), 749–759. https://doi.org/10.1016/j.ejor.2018.01.050

Li, X., Song, W., Xu, X., Zhang, J., Xia, L., & Shi, C. (2020). Experimental study on pedestrian contact force under different degrees of crowding. *Safety Science, 127*, 104713. https://doi.org/10.1016/j.ssci.2020.104713

Lovreglio, R., Borri, D., dell’Olio, L., & Ibeas, A. (2014). A discrete choice model based on random utilities for exit choice in emergency evacuations. *Safety Science, 62*, 418–426. https://doi.org/10.1016/j.ssci.2013.10.004

Moussaïd, M., Helbing, D., & Theraulaz, G. (2011). How simple rules determine pedestrian behavior and crowd disasters. *Proceedings of the National Academy of Sciences, 108*(17), 6884–6888. https://doi.org/10.1073/pnas.1016507108

Purser, D. A., & Bensilum, M. (2001). Quantification of behaviour for engineering design standards and escape time calculations. *Safety Science, 38*(2), 157–182. https://doi.org/10.1016/S0925-7535(00)00066-7

Nirwana, H., Firgiawan, W., Cokrowibowo, S., & Zainuddin, Z. (2024). An intelligent optimazitation method for evacuation route planning in the occurrence of natural disasters. *Engineering, Technology & Applied Science Research, 14*(6), 17696–17703. https://doi.org/10.48084/etasr.8538

Senanayake, G., Kieu, M., Zou, Y., & Dirks, K. N. (2024). Agent-based simulation for pedestrian evacuation: A systematic literature review. *International Journal of Disaster Risk Reduction, 111*, Article 104705. https://doi.org/10.1016/j.ijdrr.2024.104705

Seyfried, A., Steffen, B., Klingsch, W., & Boltes, M. (2005). The fundamental diagram of pedestrian movement revisited. *Journal of Statistical Mechanics: Theory and Experiment, 2005*(10), Article P10002. https://doi.org/10.1088/1742-5468/2005/10/P10002

Seyfried, A., Passon, O., Steffen, B., Boltes, M., Rupprecht, T., & Klingsch, W. (2009). New insights into pedestrian flow through bottlenecks. *Transportation Science, 43*(3), 395–406. https://doi.org/10.1287/trsc.1090.0263

Shrout, P. E., & Fleiss, J. L. (1979). Intraclass correlations: Uses in assessing rater reliability. *Psychological Bulletin, 86*(2), 420–428. https://doi.org/10.1037/0033-2909.86.2.420

Smažinka, D., Kavan, Š., Hrinko, M., Stýblová, E., & Ščurek, R. (2026). State-of-the-art review of evacuation simulation tools: Approaches, benefits and challenges. *International Journal of Safety and Security Engineering, 16*(3), 569–579. https://doi.org/10.18280/ijsse.160310

Song, X., Sun, J., Xie, H., Li, Q., Wang, Z., & Han, D. (2018). Characteristic time based social force model improvement and exit assignment strategy for pedestrian evacuation. *Physica A: Statistical Mechanics and its Applications, 505*, 530–548. https://doi.org/10.1016/j.physa.2018.03.085

Vanumu, L. D., Rao, K. R., & Tiwari, G. (2017). Fundamental diagrams of pedestrian flow characteristics: A review. *European Transport Research Review, 9*(4), Article 49. https://doi.org/10.1007/s12544-017-0264-6

Vermuyten, H., Beliën, J., De Boeck, L., Reniers, G., & Wauters, T. (2016). A review of optimisation models for pedestrian evacuation and design problems. *Safety Science, 87*, 167–178. https://doi.org/10.1016/j.ssci.2016.04.001

Weidmann, U. (1993). *Transporttechnik der Fussgänger* (Schriftenreihe des IVT 90). ETH Zürich.

Wilcoxon, F. (1945). Individual comparisons by ranking methods. *Biometrics Bulletin, 1*(6), 80–83. https://doi.org/10.2307/3001968

Wu, P., Wang, Y., Jiang, J., Wang, J., & Zhou, R. (2021). Evacuation optimization of a typical multi-exit subway station: Overall partition and local railing. *Simulation Modelling Practice and Theory, 115*, Article 102425. https://doi.org/10.1016/j.simpat.2021.102425

Yang, W., Yan, X., Hu, D., Jiang, X., Song, J., Lang, R., Xu, K., & Lian, J. (2025). A novel emergency evacuation route optimization model in flood disasters using hydrodynamic model and intelligent algorithm. *Safety Science, 182*, Article 106709. https://doi.org/10.1016/j.ssci.2024.106709

Zhang, Z., & Jia, L. (2020). Optimal guidance strategy for crowd evacuation with multiple exits: A hybrid multiscale modeling approach. *Applied Mathematical Modelling, 90*, 488–504. https://doi.org/10.1016/j.apm.2020.08.075

Zheng, X., Zhong, T., & Liu, M. (2009). Modeling crowd evacuation of a building based on seven methodological approaches. *Building and Environment, 44*(3), 437–445. https://doi.org/10.1016/j.buildenv.2008.04.002

---

# **APPENDIX A — REVISION STATUS BY SECTION** {#appendix-a-revision-status-by-section}

> **Not part of the manuscript.** This table tells the group and the adviser exactly which text changed on 24 November 2026 and which text did not.

| Section | Status | What changed / what remains |
|---|---|---|
| Title | **REVISED** | Uses the assignment-focused title; A\* removed from the comparison |
| Table of contents | **REVISED** | Rebuilt to include the actual chapters and appendices |
| 1.1 Background | **REVISED** | Added the academic justification of the assignment problem before the simulator description; kept the algorithm distinction and predicted-versus-measured aim |
| 1.2 Theoretical background | **REVISED** | Condensed to the conceptual foundations; implementation equations, constants, navigation weights, objective formula, congestion predictor, and queue rules moved to §3.13 |
| 1.3 Conceptual framework | **REVISED** | Changed IPO to IPO-Feedback; added explicit independent, controlled, and dependent variables; separated fixed-environment from disruption experiments |
| 1.4 Scope and delimitations | **REVISED** | Fixed the algorithm list; S1/S2 are the primary experiment, S3/S4 secondary with separate analyses; finite rates in every primary scenario; model-only capacity; contact-force caveat; route and hazard exclusions |
| 1.5 Statement of the problem | **REVISED** | Replaced the four questions with four aligned questions plus an exploratory prediction-error question; made the primary outcome explicit |
| 1.6 Objectives | **REVISED** | Aligned one-to-one with the research questions |
| 1.7 Hypotheses | **REVISED** | Kept the total-time null/alternative; labelled secondary outcomes exploratory; pointed to the statistical model and the ten-seed caveat |
| 1.8 Significance | **REVISED** | Narrowed claims; removed operational recommendations that the design cannot support |
| 1.9 Definition of Terms | **NEW** | Operational definitions for assignment, cohort, navigation, predicted/measured time, prediction error, finite rate, density, contact exposure, run, repeat, and stability |
| Abstract / keywords | **NEW** | Proposal-style abstract and keywords; no results are claimed |
| Data availability | **NEW** | Archive plan for manifests, exports, analysis script, and build/hardware fingerprint |
| Chapter 2 - RRL | **REVISED** | Reorganised into eight themes; added directly related indoor multi-exit assignment, bottleneck, fundamental-diagram, exit-choice, and evacuation-optimisation literature; added a scoped gap statement and a purposive-review caveat; corrected the Yang et al. author list |
| Chapter 3 — Methodology | **BLUEPRINT** | Added §3.6.1 control-condition information sets, §3.6.2 the operational definition of the common budget, §3.6.3 flow rounding, §3.12 the primary statistical model and incomplete-run rule, and §3.13 the implementation specification; renumbered verification and ethics |
| Chapter 4 — Results | **BLUEPRINT** | Removed sentence fragments; added the required tables, figures, discussion questions, and limitations. No results were invented |
| Chapter 5 — Recommendations | **PROVISIONAL** | Added nine provisional recommendations grounded in the implemented system and the literature |
| References | **REVISED** | Corrected the Yang et al. authors; added 21 directly relevant sources on multi-exit assignment, pedestrian flow, bottlenecks, exit choice, comparative strategies, and optimisation reviews; retained the verified Nirwana title as published |
| Appendix A | **NEW** | This status table |
| Appendix B | **NEW** | Revision log and evidence |

---

# **APPENDIX B — REVISION LOG AND EVIDENCE** {#appendix-b-revision-log-and-evidence}

> **Not part of the manuscript.** This appendix records why each change was made, so the group can defend the revision and so a second writer does not undo a correction.

## B.1 Corrections that change the study's claims

1. **A\* was removed from the assignment comparison.** A\* is the navigation layer, not an assignment method. The previous text listed A\*, ACO, PSO, local search, and network flow as if they were comparable. Keeping A\* in that list would have made the comparison invalid. The revised condition list has ten assignment conditions (the unassisted baseline plus nine experimental methods); exhaustive search is a separate exact reference, and A\* and flow fields are held constant.
2. **The algorithm list is now the implemented list.** The implemented selectable methods are nearest, equal split, capacity-aware greedy, congestion-aware greedy, exhaustive, local search, ACO, PSO, static minimum-cost flow, and time-expanded minimum-cost flow. "Flow assignment" is a helper for the flow models, not a separate method. Exhaustive search is an exact reference for small instances, not a main condition.
3. **ACO and PSO are described as hybrids.** Both are seeded by a local search that starts from the congestion-aware greedy assignment; ACO also runs a final polish, and PSO's global best starts at the seed. The previous draft implied a pure metaheuristic comparison. The revised text requires seed cost and final cost to be reported separately.
4. **The objective is stated exactly.** Only time, congestion, and queue terms are implemented; contact force, route switching, and hazard terms are not. The "safety" and "disruption" presets reweight the three implemented terms, so the study does not claim a safety-optimised or hazard-aware result.
5. **The congestion predictor is described as a prediction, not a measurement.** The previous text said congestion-related costs were incorporated without saying how. The revised text gives the demand-to-capacity model, the lane-width heuristic, the platoon correction, and the per-agent normalisation, and keeps measured density separate.
6. **Queue semantics are corrected.** `exit_service_rate = 0` means unlimited admission and a zero queue term; a finite rate is a single-server interval. Receiving capacity binds only when agents are retained. The previous text implied that exit capacity was always active.
7. **The result is now a measured outcome, not the optimizer's score.** The primary outcome is the last recorded admission minus run start. The optimizer's predicted makespan is a separate quantity, and the prediction error is an explicit exploratory question.
8. **The study does not claim real-world validity.** The scope now states that the results are simulation-relative and that service rates and contact forces are models, not measurements.
9. **The study does not claim route optimization.** The optimizer chooses exits only. Parallel corridors to the same exit cannot be split. Route authoring is outside scope.
10. **The study does not claim hazard awareness.** Gas/smoke/heat and water systems exist in the program but are not coupled to the optimizer and are not recorded as hazard exposure. They are excluded, not silently ignored.

## B.2 Corrections to the literature review

1. **Yang et al. (2025) author list corrected.** The previous reference listed "Yang, X., Zhu, H., Wan, J., Li, Y., & Chen, Z." The published article is by Yang, W., Yan, X., Hu, D., Jiang, X., Song, J., Lang, R., Xu, K., and Lian, J. The reference was corrected against the DOI record.
2. **The Nirwana et al. (2024) title is retained as published.** The publisher's record contains "Optimazitation"; this is the published spelling, not a transcription error introduced here. Do not "fix" it without checking the publisher's version of record.
3. **The "20 datasets" claim was softened.** The reviewed abstract and record do not establish that number. The revised text says "in their experiments" and does not assert a dataset count.
4. **The review is now thematic and comparative.** The previous chapter summarised papers one by one. The revised chapter groups them by problem, compares their simulation level and evaluation, and ends with an explicit gap.
5. **Algorithm-family references were added.** A\*, Dijkstra, ACO, PSO, and network flow now have standard citations, so the study does not rely only on application papers for method definitions.
6. **Directly related evacuation literature was added.** The revised chapter cites indoor multi-exit assignment (Abdelghany et al., 2014; Song et al., 2018; Hao et al., 2014; Fu et al., 2021), multi-exit station and exit-placement studies (Wu et al., 2021; Kurdi et al., 2018), dynamic assignment and guidance (Guo, 2018; Zhang & Jia, 2020), comparative strategy studies (Chen & Zhan, 2008; Koo et al., 2013), optimisation reviews (Vermuyten et al., 2016), pedestrian-flow and bottleneck work (Seyfried et al., 2005; Hoogendoorn & Daamen, 2005; Vanumu et al., 2017; Daamen & Hoogendoorn, 2012), exit-choice behaviour (Haghani & Sarvi, 2016; Lovreglio et al., 2014), and crowd-model reviews (Zheng et al., 2009; Duives et al., 2013; Helbing et al., 2005; Senanayake et al., 2024).
7. **The gap statement was scoped.** The chapter now says explicitly that the review is purposive, not systematic, and that the gap is limited to the studies reviewed. It claims a comparison protocol, not priority.

## B.3 What was deliberately not changed

1. **The general topic and the simulator.** The study remains a comparative evaluation of multi-exit assignment in a Godot voxel simulation.
2. **The Social Force Model as the movement layer.** It was already the correct model; the revision only makes the implemented equations, parameters, and limitations explicit.
3. **The primary outcome.** Total evacuation completion time remains the primary outcome, as in the original hypothesis.
4. **The reference list's core sources.** Cuesta et al., Helbing and Molnár, Helbing et al., Ishida and Miki, Nirwana et al., Smažinka et al., and Yang et al. remain; only errors and missing method references were corrected.
5. **The qualitative significance claims about students, educators, and the community.** They were retained, with the operational claims narrowed.

## B.4 What still must be done by the group

1. Run the experiments in Chapter 3 and fill Chapter 4. Do not fabricate results.
2. Decide whether the scale and disruption scenarios remain secondary or are dropped for time; if dropped, say so in the scope.
3. Confirm the seed count with the statistician or adviser; ten seeds is a resource-constrained plan, not a power calculation.
4. Confirm the finite service rates with the panel; they are model inputs, not measurements.
5. Verify every remaining reference against its DOI or publisher record. The new multi-exit, bottleneck, fundamental-diagram, and exit-choice sources were checked against OpenAlex/Crossref records; the full texts still need to be read before their method and evaluation columns are treated as final.
6. Remove the revision tags and Appendices A and B before submission.
7. If the group keeps the phrase "route optimization" in the title or abstract, justify it as exit assignment or change the phrase. The current title avoids the ambiguity.

## B.5 Response to the second review

| Review issue | What was changed | Where |
|---|---|---|
| Theoretical background reads like implementation documentation | Chapter 1 now keeps the conceptual argument; the force equations, constants, navigation weights, objective formula, congestion predictor, and queue rules were moved to a new implementation-specification section | §1.2, §3.13 |
| “Common objective and budget” was underspecified | The budget is defined as a 2000 ms wall-clock limit inside C5–C7 only; deterministic/greedy and flow conditions are reported at their actual time. Every solve reports solver time, pipeline time, objective evaluations, seed cost, final cost, best-so-far cost, and termination reason | §3.6.2, §3.10 |
| ACO/PSO hybrids and flow rounding were not auditable | Seed cost and final cost are required; flow relaxation, largest-flow rounding, split count, repricing, kept-seed flag, and rounding time are specified | §3.6.3, §3.13.4 |
| Controls were not interpretable | C0, C1, and C2 are defined as distinct reference policies with different information sets; C0's choice-noise variation is separated from search variation | §3.6.1, §3.8, §3.12 |
| Repeated seeds were over-interpreted | Stability is defined as across-seed CV with a 95% CI and same-seed ICC(2,1); the 10% “stable” threshold is descriptive; ten seeds is explicitly not a power calculation | §1.7, §3.12 |
| Incomplete runs and censoring were ambiguous | Completion, incomplete runs, complete-case primary analysis, horizon-censored sensitivity analysis, and software-error exclusion are pre-specified | §3.8, §3.12 |
| Primary statistical question was underspecified | The unit of analysis, separate-by-scenario repeated-measures design, assumption-check decision rule, primary test, nine pre-specified C0 contrasts with Holm correction, the 45-pairwise exploratory set, effect sizes, and alpha are specified | §3.12 |
| Literature gap was too broad | The review is labelled purposive, not systematic; the gap is limited to the studies reviewed; the study claims a comparison protocol, not priority | §2.8 |
| Queue-aware claims could be inconsistent | Every primary scenario uses finite service rates; no primary run uses rate 0; a zero rate would make the queue term zero and the condition would not be called queue-aware | §1.4, §3.7 |
| Chapter 2 lacked directly relevant literature | Added indoor multi-exit assignment, multi-exit building/subway, exit placement, dynamic flow assignment, guidance, bottleneck, fundamental-diagram, door-capacity, exit-choice, and optimisation-review sources | §2.2–2.6, Table 1, References |

## B.6 Implementation update — 28 November 2026

The following program and paper corrections were made after the 24 November revision:

1. **Fixture capacity.** S1/S2 use a 30 x 20 m fresh-grid fixture with 1.0 m spawn clearance and 150 agents at 0.25 persons/m². The 300-agent cell was tested and rejected; S3/S4 are omitted.
2. **Isolated fixture grid.** The experiment builds a fresh navigation grid and hides the open save's grid; it does not clear or mutate the live terrain. Hazard/water systems are opt-in and outside the experiment.
3. **Single-solve policy.** S1/S2 use `solve_mode = single`, which disables periodic, queue, spawn, environment, and exit triggers after the first accepted solve. S3/S4 are omitted; they are not part of the reported design.
4. **Per-scenario conditions.** The primary scenarios use all ten conditions; the reduced 200-cell manifest is `experiments/assignment_150_v1.json`. S3/S4 are omitted.
5. **Prediction alignment.** The export now records first-solve remaining, predicted completion from start, measured remaining, and aligned errors. The paper's sign convention is `measured − predicted`.
6. **Run-relative time.** Peak-density time and first/last assignment times are exported run-relative, with absolute values retained as separate fields.
7. **Pre-movement and first solve.** The experiment records a 6.0 s pre-movement mean; S1/S2 request the first solve at run start.
8. **Analysis.** `experiments/analyze_export.py` now uses complete runs only, treats 0 as missing, reports per-condition/scenario descriptives, CV bootstrap intervals, ICC(2,1), aligned prediction error, nine C0 contrasts with Holm, effect sizes, and optional figures. The 45-pairwise set is exploratory.
9. **Build field.** `config/version` is 0.1.0, so exported `build` is populated.
